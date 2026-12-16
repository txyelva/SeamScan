import CoreGraphics
import Foundation
import Observation
import SharedKit
import StitchKit

/// 长图编辑页的状态机：载入 → 检测 → 编辑 ⇄ 导出。
@Observable
public final class StitchEditorModel: Identifiable {
    public enum Phase: Equatable {
        case loading
        case analyzing(progress: Double)
        case editing
        case exporting
        case failed(String)
    }

    public enum SeamMode: Equatable {
        case browsing
        case overview
        case focused(Int)

        public var focusedIndex: Int? {
            if case .focused(let index) = self { return index }
            return nil
        }
    }

    public enum SeamSide: Equatable { case upper, lower }

    private struct SeamAdjustment: Equatable {
        let legacy: SeamOverride?
        let rows: SeamCut?
    }

    private struct SeamDrag {
        let index: Int
        let side: SeamSide
        let start: SeamCut
        let prior: SeamAdjustment
        let initialCrop: StitchCrop
        let initialPlan: StitchPlan
        let pointsPerPixel: CGFloat
        let limits: ClosedRange<Int>
    }

    public let id = UUID()
    private let input: StitchInput
    private var workspace: StitchWorkspace?
    private var pickedImages: [PickedImage] = []
    private var source: (any StitchImageSource)?
    private var options = StitchOptions()

    public private(set) var phase: Phase = .loading
    public private(set) var analysis: StitchAnalysis?
    public private(set) var overrides: [Int: SeamOverride] = [:]
    private var seamRows: [Int: SeamCut] = [:]
    private var seamUndo: [Int: [SeamAdjustment]] = [:]
    private var seamDrag: SeamDrag?
    public private(set) var seamMode = SeamMode.browsing
    public private(set) var focusedSeamSource: StitchPlan?
    private var uncroppedPlan: StitchPlan?
    public private(set) var crop = StitchCrop()
    public private(set) var redactions: [StitchRedaction] = []
    public private(set) var editRevision = 0
    public private(set) var isStatusBarCleaned = false
    /// 检测到固定侧栏（Duo 侧栏）时长图里侧栏的处理方式；没有侧栏时不起作用
    public private(set) var railMode = SideRailMode.singleChrome
    public private(set) var plan: StitchPlan?
    public private(set) var previewRenderer: StitchPreviewRenderer?
    public var notice: String?

    public var isVideo: Bool {
        switch input {
        case .videoURL, .videoLoader: true
        default: false
        }
    }

    public var jobID: UUID? {
        guard case .inbox(let id, _) = input else { return nil }
        return UUID(uuidString: id)
    }

    public private(set) var didSave = false
    public private(set) var isAutomaticPreview = false
    public private(set) var screenshotFrame = ScreenshotFrame.plain

    public func setScreenshotFrame(_ frame: ScreenshotFrame) {
        guard canEdit, seamMode == .browsing, frame != screenshotFrame else { return }
        screenshotFrame = frame
        editRevision += 1
    }

    public var canEdit: Bool { phase == .editing }
    public var visibleRedactions: [StitchRedaction] { redactions.map { $0.shifted(dy: -CGFloat(crop.top)) } }
    public var statusBarAvailable: Bool { statusBar(croppedTop: 0) != nil }
    public var visibleStatusBar: StitchStatusBar? { isStatusBarCleaned ? statusBar(croppedTop: crop.top) : nil }
    public var canEditSeams: Bool { canEdit && redactions.isEmpty }
    public var canOpenSeamEditor: Bool { canEditSeams && plan?.seams.isEmpty == false }
    public var uncroppedHeight: Int { Int(uncroppedPlan?.canvasSize.height ?? 0) }
    public var lowConfidenceCount: Int { plan?.seams.filter(\.isLowConfidence).count ?? 0 }
    public var draggedSeam: Int? { seamDrag?.index }
    public var tiledPreviewPlan: StitchPlan? { seamDrag?.initialPlan ?? plan }
    /// 只有检测到固定侧栏时才在编辑页显示「侧栏」切换
    public var sideRails: FixedSideRails { analysis?.sideRails ?? .none }
    public var hasSideRails: Bool { !sideRails.isEmpty }

    public convenience init(automatic preview: StitchRecentPreview) {
        self.init(input: .prepared(preview))
    }

    public init(input: StitchInput = .localFiles([]), automaticPreview: Bool = true) {
        self.input = input
        guard case .prepared(let preview) = input else { return }
        let source = preview.analysis.alignedSource(FileImageSource(preview.images.map(\.fileURL)))
        self.source = source
        workspace = preview.workspace
        pickedImages = preview.images
        options = preview.options
        railMode = preview.options.sideRailMode
        analysis = preview.analysis
        uncroppedPlan = preview.plan
        plan = preview.plan
        previewRenderer = StitchPreviewRenderer(source: source, workspace: preview.workspace)
        phase = .editing
        isAutomaticPreview = automaticPreview
    }

    public func start(pipeline: StitchPipeline, options: StitchOptions) async {
        await startPrepared(pipeline: pipeline, options: options) {
            if case .localFiles(let files) = input {
                let imported = try await LocalDocumentImport.prepare(files, allowsPDF: false)
                workspace = imported.workspace
                return (FileImageSource(imported.images), nil)
            }
            if case .imported(let imported) = input {
                workspace = imported.workspace
                return (FileImageSource(imported.images), nil)
            }
            let workspace = try StitchWorkspace()
            self.workspace = workspace
            switch input {
            case .localFiles, .imported, .prepared:
                throw StitchError.renderFailed
            case .videoURL(let url):
                phase = .analyzing(progress: 0)
                let result = try await LocalVideoImport.convert(
                    url, options: options, directory: workspace.url, progress: reportProgress
                )
                return (FileImageSource(result.keyframeURLs), result.analysis)
            case .videoLoader(let load):
                phase = .analyzing(progress: 0)
                let result = try await load(options, workspace.url, reportProgress)
                return (FileImageSource(result.keyframeURLs), result.analysis)
            case .imageLoader(let load):
                let images = try await load(workspace.url)
                pickedImages = images
                return (FileImageSource(images.map(\.fileURL)), nil)
            case .inbox(let id, let load):
                guard let job = try? load(id) else { throw InboxStore.Issue.invalidJob }
                let files = try await Self.copyImages(job, to: workspace.url)
                let analysis = try job.manifest.analysisJSON.map {
                    try JSONDecoder().decode(StitchAnalysis.self, from: $0)
                }
                return (FileImageSource(files), analysis)
            }
        }
    }

    public func start(
        pipeline: StitchPipeline, options: StitchOptions,
        load: () async throws -> any StitchImageSource
    ) async {
        await startPrepared(pipeline: pipeline, options: options) { (try await load(), nil) }
    }

    private func startPrepared(
        pipeline: StitchPipeline, options: StitchOptions,
        load: () async throws -> (any StitchImageSource, StitchAnalysis?)
    ) async {
        guard phase == .loading else { return }
        self.options = options
        railMode = options.sideRailMode
        do {
            let (source, preparedAnalysis) = try await load()
            try Task.checkCancellation()
            let analysis: StitchAnalysis
            if let preparedAnalysis {
                analysis = preparedAnalysis
            } else {
                phase = .analyzing(progress: 0)
                analysis = try await pipeline.analyze(source, options: options, progress: reportProgress)
            }
            let plan = try makePlan(analysis, overrides: [:])
            try Task.checkCancellation()
            let alignedSource = analysis.alignedSource(source)
            self.source = alignedSource
            self.analysis = analysis
            self.uncroppedPlan = plan
            self.plan = crop.apply(to: plan)
            self.previewRenderer = StitchPreviewRenderer(source: alignedSource, workspace: workspace)
            phase = .editing
        } catch {
            phase = .failed(Self.describe(error))
        }
    }

    @concurrent
    private static func copyImages(_ job: InboxJob, to directory: URL) async throws -> [URL] {
        try job.images.map { source in
            try Task.checkCancellation()
            let local = directory.appending(path: source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: local)
            return local
        }
    }

    private var reportProgress: @Sendable (Double) -> Void {
        { [weak self] value in
            Task { @MainActor in
                guard let self, case .analyzing(let current) = self.phase, value >= current else { return }
                self.phase = .analyzing(progress: value)
            }
        }
    }

    public func moveSeam(_ seam: SeamMarker, translation: CGFloat, pointsPerPixel: CGFloat) {
        guard let analysis, analysis.imageSizes.indices.contains(seam.index) else { return }
        let visibleHeight = Int(analysis.imageSizes[seam.index].height) - analysis.fixedRegions.top - analysis.fixedRegions.bottom
        let offset = Self.draggedOffset(
            startingAt: seam.overlap.offset, translation: translation, pointsPerPixel: pointsPerPixel,
            scrollHeight: visibleHeight
        )
        guard offset != seam.overlap.offset else { return }
        var edit = overrides[seam.index] ?? SeamOverride()
        edit.offset = offset
        updateSeam(seam.index, edit)
    }

    public static func draggedOffset(startingAt offset: Int, translation: CGFloat, pointsPerPixel: CGFloat, scrollHeight: Int) -> Int {
        guard pointsPerPixel > 0, translation.isFinite else { return offset }
        let target = CGFloat(offset) + translation / pointsPerPixel
        return Int(min(max(target, 0), CGFloat(scrollHeight)).rounded())
    }

    public func changeCut(_ index: Int, position: Double) {
        var edit = overrides[index] ?? SeamOverride()
        edit.cutPosition = position
        updateSeam(index, edit)
    }

    public func openSeamEditor(revealFirstUncertain: Bool = false) {
        guard seamMode == .browsing, canOpenSeamEditor else { return }
        seamMode = .overview
        if revealFirstUncertain, let index = plan?.seams.first(where: \.isLowConfidence)?.index {
            focusSeam(index)
        }
    }

    public func focusSeam(_ index: Int) {
        guard seamMode == .overview, canEditSeams, let analysis,
              plan?.seams.contains(where: { $0.index == index }) == true else { return }
        var rows = seamRows
        rows[index] = SeamCut(upperEnd: Int(analysis.imageSizes[index].height), lowerStart: 0)
        guard let source = try? makePlan(analysis, overrides: overrides, rows: rows) else { return }
        focusedSeamSource = source
        seamMode = .focused(index)
    }

    public func focusedSeamCut(_ index: Int) -> SeamCut? {
        guard seamMode.focusedIndex == index, let uncroppedPlan, let analysis else { return nil }
        return rows(at: index, in: uncroppedPlan, analysis: analysis)
    }

    public var focusedSourceStatusBar: StitchStatusBar? {
        isStatusBarCleaned ? statusBar(croppedTop: 0) : nil
    }

    public func finishSeamFocus() {
        guard seamMode.focusedIndex != nil else { return }
        cancelSeamDrag()
        seamMode = canOpenSeamEditor ? .overview : .browsing
        focusedSeamSource = nil
    }

    public func closeSeamEditor() {
        cancelSeamDrag()
        seamMode = .browsing
        focusedSeamSource = nil
    }

    public func resetSeam(_ index: Int) {
        guard seamDrag == nil else { return }
        let prior = adjustment(at: index)
        guard isSeamAdjusted(index), setAdjustment(SeamAdjustment(legacy: nil, rows: nil), at: index),
              prior != adjustment(at: index) else { return }
        seamUndo[index, default: []].append(prior)
    }

    public func isSeamAdjusted(_ index: Int) -> Bool {
        overrides[index] != nil || seamRows[index] != nil
    }

    public func canUndoSeamAdjustment(_ index: Int) -> Bool {
        seamUndo[index]?.isEmpty == false
    }

    public func undoSeamAdjustment(_ index: Int) {
        guard seamDrag == nil, let prior = seamUndo[index]?.last, setAdjustment(prior, at: index) else { return }
        seamUndo[index]?.removeLast()
    }

    public func dragSeam(_ index: Int, side: SeamSide, translation: CGFloat, pointsPerPixel: CGFloat) {
        guard seamMode.focusedIndex == index, canEditSeams, translation.isFinite,
              pointsPerPixel.isFinite, pointsPerPixel > 0,
              let analysis, analysis.overlaps.indices.contains(index), let uncroppedPlan, let plan,
              let seamY = plan.seams.first(where: { $0.index == index })?.canvasY else { return }

        let drag: SeamDrag
        if let seamDrag {
            guard seamDrag.index == index, seamDrag.side == side else { return }
            drag = seamDrag
        } else {
            guard abs(translation) >= pointsPerPixel * 0.5 else { return }
            let start = rows(at: index, in: uncroppedPlan, analysis: analysis)
            let fixed = analysis.fixedRegions
            // 留下可见的一段内容，避免相邻两条缝在屏幕上挤成一条。
            let sourceIndex = side == .upper ? index : index + 1
            let safeRows = Int(min(ceil(44 / pointsPerPixel), analysis.imageSizes[sourceIndex].height))
            let limits: ClosedRange<Int>
            switch side {
            case .upper:
                let previous = index == 0 ? fixed.top : rows(at: index - 1, in: uncroppedPlan, analysis: analysis).lowerStart
                let visibleLimit = start.upperEnd - seamY + 1
                limits = min(max(previous + safeRows, visibleLimit), start.upperEnd)...Int(analysis.imageSizes[index].height)
            case .lower:
                let next = index + 1 < analysis.overlaps.count
                    ? rows(at: index + 1, in: uncroppedPlan, analysis: analysis).upperEnd
                    : Int(analysis.imageSizes[index + 1].height) - fixed.bottom
                let visibleLimit = start.lowerStart + Int(plan.canvasSize.height) - seamY - 1
                limits = 0...max(min(next - safeRows, visibleLimit), start.lowerStart)
            }
            drag = SeamDrag(index: index, side: side, start: start, prior: adjustment(at: index),
                            initialCrop: crop, initialPlan: plan, pointsPerPixel: pointsPerPixel, limits: limits)
            seamDrag = drag
        }

        let current = rows(at: index, in: uncroppedPlan, analysis: analysis)
        let delta = translation / drag.pointsPerPixel
        let start = side == .upper ? drag.start.upperEnd : drag.start.lowerStart
        let row = Int(min(max(CGFloat(start) - delta, CGFloat(drag.limits.lowerBound)),
                          CGFloat(drag.limits.upperBound)).rounded())
        var target = drag.start
        switch side {
        case .upper: target.upperEnd = row
        case .lower: target.lowerStart = row
        }
        guard target != current else { return }
        let next = target == drag.start ? drag.prior : SeamAdjustment(legacy: drag.prior.legacy, rows: target)
        _ = setAdjustment(next, at: index)
    }

    public func finishSeamDrag(index: Int, side: SeamSide) {
        guard let drag = seamDrag, drag.index == index, drag.side == side else { return }
        seamDrag = nil
        if drag.prior != adjustment(at: drag.index) {
            seamUndo[drag.index, default: []].append(drag.prior)
        }
    }

    public func cancelSeamDrag(index: Int? = nil, side: SeamSide? = nil) {
        guard let drag = seamDrag, index == nil || index == drag.index, side == nil || side == drag.side else { return }
        _ = setAdjustment(drag.prior, at: drag.index)
        seamDrag = nil
    }

    private func rows(at index: Int, in plan: StitchPlan, analysis: StitchAnalysis) -> SeamCut {
        if let cut = plan.cut(at: index) { return cut }
        let top = analysis.fixedRegions.top
        let lowerEnd = Int(analysis.imageSizes[index + 1].height) - analysis.fixedRegions.bottom
        let upperEnd = plan.segments.last(where: { $0.sourceIndex == index }).map { Int($0.sourceRect.maxY) } ?? top
        let lowerStart = plan.segments.first(where: { $0.sourceIndex == index + 1 }).map { Int($0.sourceRect.minY) } ?? lowerEnd
        return SeamCut(upperEnd: upperEnd, lowerStart: lowerStart)
    }

    private func adjustment(at index: Int) -> SeamAdjustment {
        SeamAdjustment(legacy: overrides[index], rows: seamRows[index])
    }

    private func updateSeam(_ index: Int, _ edit: SeamOverride?) {
        let prior = adjustment(at: index)
        guard prior.legacy != edit,
              setAdjustment(SeamAdjustment(legacy: edit, rows: nil), at: index) else { return }
        seamUndo[index, default: []].append(prior)
    }

    @discardableResult
    private func setAdjustment(_ adjustment: SeamAdjustment, at index: Int) -> Bool {
        guard canEditSeams, let analysis, analysis.overlaps.indices.contains(index) else { return false }
        var updated = overrides
        updated[index] = adjustment.legacy
        var updatedRows = seamRows
        updatedRows[index] = adjustment.rows
        do {
            var plan = try makePlan(analysis, overrides: updated, rows: updatedRows)
            if seamMode.focusedIndex == index, let current = uncroppedPlan {
                let previous = index > 0 ? rows(at: index - 1, in: current, analysis: analysis) : nil
                let next = index + 1 < analysis.overlaps.count ? rows(at: index + 1, in: current, analysis: analysis) : nil
                func keepsNeighbors(in candidate: StitchPlan) -> Bool {
                    (previous.map { rows(at: index - 1, in: candidate, analysis: analysis) == $0 } ?? true)
                        && (next.map { rows(at: index + 1, in: candidate, analysis: analysis) == $0 } ?? true)
                }
                if !keepsNeighbors(in: plan) {
                    guard seamDrag == nil else { return false }
                    // 恢复或撤销后，历史切点可能与后来调整的相邻拼缝相撞。
                    let desiredPlan = try makePlan(analysis, overrides: updated)
                    var desired = adjustment.rows ?? rows(at: index, in: desiredPlan, analysis: analysis)
                    if let previous { desired.upperEnd = max(desired.upperEnd, previous.lowerStart + 1) }
                    if let next { desired.lowerStart = min(desired.lowerStart, max(0, next.upperEnd - 1)) }
                    updatedRows[index] = desired
                    plan = try makePlan(analysis, overrides: updated, rows: updatedRows)
                    guard keepsNeighbors(in: plan) else { return false }
                }
            }
            let updatedCrop = (seamDrag?.initialCrop ?? crop).clamped(to: Int(plan.canvasSize.height))
            let cropped = updatedCrop.apply(to: plan)
            // 拼缝到达已裁剪的边缘时停住，保留用户设置的首尾裁剪。
            if let drag = seamDrag, updatedCrop != drag.initialCrop || !cropped.seams.contains(where: { $0.index == index }) {
                return false
            }
            overrides = updated
            seamRows = updatedRows
            self.uncroppedPlan = plan
            crop = updatedCrop
            self.plan = cropped
            if let focused = seamMode.focusedIndex, !cropped.seams.contains(where: { $0.index == focused }) {
                finishSeamFocus()
            }
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    public func setCrop(_ crop: StitchCrop) {
        guard canEdit, let uncroppedPlan else { return }
        self.crop = crop.clamped(to: uncroppedHeight)
        plan = self.crop.apply(to: uncroppedPlan)
    }

    /// 切换侧栏模式：拼缝、手动调整、首尾裁剪都保留（各段的行不受模式影响），
    /// 打码随内容一起平移（裁去左侧栏时画布原点右移了侧栏宽度）。
    public func setRailMode(_ mode: SideRailMode) {
        guard canEdit, seamMode == .browsing, hasSideRails, mode != railMode, let analysis else { return }
        let previous = railMode
        railMode = mode
        do {
            let updated = try makePlan(analysis, overrides: overrides, rows: seamRows)
            uncroppedPlan = updated
            crop = crop.clamped(to: Int(updated.canvasSize.height))
            plan = crop.apply(to: updated)
            let dx = CGFloat(Self.contentX(mode, rails: sideRails) - Self.contentX(previous, rails: sideRails))
            if dx != 0 { redactions = redactions.map { $0.shifted(dx: dx, dy: 0) } }
            editRevision += 1
        } catch {
            railMode = previous
            notice = Self.describe(error)
        }
    }

    /// 内容第一列在画布上的 x：裁去侧栏时是 0，其余模式是左侧栏宽度
    public static func contentX(_ mode: SideRailMode, rails: FixedSideRails) -> Int {
        mode == .cropRail ? 0 : rails.leftWidth
    }

    public func addRedaction(_ stroke: StitchRedaction) {
        guard canEdit, !stroke.isEmpty else { return }
        redactions.append(stroke.shifted(dy: CGFloat(crop.top)))
        editRevision += 1
    }

    public func undoRedaction() {
        guard canEdit, !redactions.isEmpty else { return }
        redactions.removeLast()
        editRevision += 1
    }

    public func toggleStatusBar() {
        guard canEdit, statusBarAvailable else { return }
        isStatusBarCleaned.toggle()
        editRevision += 1
    }

    private func statusBar(croppedTop: Int) -> StitchStatusBar? {
        guard let first = analysis?.imageSizes.first, let fixedTop = uncroppedPlan?.fixedRegions.top else { return nil }
        return StitchStatusBar(sourceSize: first, fixedTop: fixedTop, croppedTop: croppedTop)
    }

    private func makePlan(_ analysis: StitchAnalysis, overrides: [Int: SeamOverride], rows: [Int: SeamCut] = [:]) throws -> StitchPlan {
        // 超过单图导出上限时仍可编辑和切片。
        try StitchPlanner.makePlan(analysis, overrides: overrides, cuts: rows, railMode: railMode,
                                   lowConfidenceThreshold: options.lowConfidenceThreshold)
    }

    public func save(format: ImageFormat, deleteOriginals: Bool, photos: any PhotoSaving) async {
        guard canEdit, seamMode == .browsing else { return }
        phase = .exporting
        defer { phase = .editing }
        do {
            let urls = try await renderFiles(format: format, sliceHeight: nil)
            defer { removeExportFiles(urls) }
            try await photos.saveToPhotos(fileURL: urls[0])
            didSave = true
        } catch {
            notice = "未能存入相册。\(Self.describe(error))"
            return
        }

        guard deleteOriginals, pickedImages.count > 1 else {
            notice = "已保存"
            return
        }
        let identifiers = pickedImages.compactMap(\.assetIdentifier)
        // 没有全部原图的标识时保留整组，避免只删掉其中一部分。
        do {
            guard identifiers.count == pickedImages.count else { throw AppError.photoDeleteDenied }
            let deleted = try await photos.deleteAssets(identifiers: identifiers)
            notice = deleted ? "已保存" : "已保存，原图已保留"
        } catch {
            notice = "已保存，原图已保留。\(Self.describe(error))"
        }
    }

    public func prepareShare(format: ImageFormat, sliceHeight: Int? = nil) async -> [URL]? {
        guard canEdit, seamMode == .browsing else { return nil }
        phase = .exporting
        defer { phase = .editing }
        do {
            return try await renderFiles(format: format, sliceHeight: sliceHeight)
        } catch {
            notice = Self.describe(error)
            return nil
        }
    }

    public func removeExportFiles(_ urls: [URL]) {
        if let directory = urls.first?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func renderFiles(format: ImageFormat, sliceHeight: Int?) async throws -> [URL] {
        guard var plan, var source else { throw StitchError.renderFailed }
        if !redactions.isEmpty || visibleStatusBar != nil {
            let redacted = StitchRedactedSource(
                plan: plan, source: source, redactions: visibleRedactions, statusBar: visibleStatusBar
            )
            plan = redacted.plan
            source = redacted
        }
        if let sliceHeight {
            guard sliceHeight > 0 else { throw AppError.invalidSliceHeight }
        } else {
            let size = screenshotFrame.layout(for: plan.canvasSize).size
            let pixels = Int(size.width * size.height)
            guard pixels <= options.maximumOutputPixels else { throw StitchError.outputTooLarge(pixels: pixels) }
        }
        let workspace = try workspace ?? StitchWorkspace()
        self.workspace = workspace
        return try await Self.write(plan, sliceHeight: sliceHeight, source: source, format: format, workspace: workspace,
                                    name: analysis?.imageSizes.count == 1 ? "截图" : "长图", frame: sliceHeight == nil ? screenshotFrame : .plain)
    }

    @concurrent
    private static func write(
        _ plan: StitchPlan, sliceHeight: Int?, source: any StitchImageSource, format: ImageFormat, workspace: StitchWorkspace,
        name: String, frame: ScreenshotFrame
    ) async throws -> [URL] {
        let plans = try sliceHeight.map { try ImageSlicer.smartPlans(plan, source: source, maxSliceHeight: $0) } ?? [plan]
        let directory = workspace.url.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let renderer = MappedFileStitchRenderer(scratchDirectory: directory)
            return try plans.enumerated().map { index, plan in
                try Task.checkCancellation()
                let filename = sliceHeight != nil ? String(format: "长图-%03d", index + 1) : name
                let url = directory.appending(path: filename).appendingPathExtension(format.fileExtension)
                try renderer.render(plan, source: source, to: url, format: format, frame: frame)
                return url
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    public static func describe(_ error: Error) -> String {
        switch error {
        case StitchError.notEnoughImages: "请至少选择一张截图。"
        case StitchError.mismatchedWidths: "截图宽度不一致。请选择同一设备、同一方向的截图。"
        case StitchError.invalidFixedRegions: "无法识别截图的上下栏。请关闭「自动去除重复的顶栏和底栏」后重试。"
        case StitchError.outputTooLarge: "当前格式或单张图片的尺寸超出上限。请切片导出，或改用 PNG 后重试。"
        case StitchError.renderFailed: "无法生成长图。请确认设备有足够的存储空间，或尝试切片导出。"
        case StitchError.cancelled, is CancellationError: "操作已取消。"
        case StitchError.notImplemented(let name): "暂不支持\(name)。"
        case ImageIOError.cannotOpen, ImageIOError.cannotDecode: "无法打开截图。请确认原图能在相册中打开，再重新选择。"
        case ImageIOError.cannotCreateDestination, ImageIOError.cannotFinalize:
            "无法写入图片。请检查存储空间，或改用 PNG 或切片导出。"
        case let error as StitchVideoImportError: error.localizedDescription
        case let error as LocalDocumentImport.Issue: error.localizedDescription
        case let error as InboxStore.Issue: error.localizedDescription
        case let error as AppError: error.localizedDescription
        default: "请检查照片权限和设备存储空间，然后重试。"
        }
    }
}
