import CoreImage
import CoreImage.CIFilterBuiltins
import LibraryKit
import Observation
import ScanKit
import SharedKit
import ImageIO

/// 拍完之后、存入文库之前的预览页状态。
@Observable
public final class ScanReviewModel: Identifiable {
    public nonisolated struct HorizontalCrop: Equatable, Sendable {
        public let start: Double
        public let end: Double

        func bounds(in extent: CGRect) -> CGRect {
            let left = (extent.width * start).rounded()
            let right = (extent.width * end).rounded()
            return CGRect(x: extent.minX + left, y: extent.minY, width: right - left, height: extent.height)
        }
    }

    public struct DraftPage: Identifiable {
        /// 滤镜之外的整页修整（`PagePolish`）。「原图」滤镜什么都不做。
        /// 默认两项都开：拍书时手指、床单角和歪斜几乎每页都有，审片页一眼就是修好的样子。
        public nonisolated struct Processing: Equatable, Sendable {
            public var filter: ScanFilter
            public var keepsOriginalColors = false
            /// 去手指 · 净边：补掉贴边的手指、床单角、暗边，裁掉邻页残边
            public var clearsEdges = true
            /// 自动摆正：按文字行 / 框线 / 纸边转正、拉正梯形，横排正文温和补正比例
            public var straightens = true

            public var shouldClearEdges: Bool { clearsEdges && filter != .original }
            public var shouldStraighten: Bool { straightens && filter != .original }
            public var polishOptions: PagePolish.Options? {
                guard shouldClearEdges || shouldStraighten else { return nil }
                return PagePolish.Options(cleanEdges: shouldClearEdges, straighten: shouldStraighten)
            }
        }

        public let id = UUID()
        let loadOriginal: () -> ScanReviewImage?
        public var processing: Processing
        public var crop: HorizontalCrop?
        public var spreadID: UUID?
        /// 这一页在完整原图上的四角（归一化、原点左下）。nil = 整张原图。原图本身从不裁切。
        public var quad: DocumentQuad?
        /// 相机双页拍出的两页共享外框和中缝；调整任一页的裁边都会同时更新两页
        public var spread: SpreadGeometry?
        /// 摊开书里的一页（相机认出中缝）：保存时按书页压平
        public var isBookPage = false
        /// 进入预览时是否自动检查跨页（相机已经按模式决定过的页不再自动拆）
        public var autoSplit = true
        /// 拍照时检测到的四角 / 双页几何，用于「重置为检测结果」
        public var detectedQuad: DocumentQuad?
        public var detectedSpread: SpreadGeometry?

        /// 可以在完整原图上调整裁边（手动 / 自动按比例拆开的旧式跨页不行，先还原跨页）
        public var canEditCrop: Bool { crop == nil }
    }

    /// 相机双页：外框 + 中缝，`isLeft` 表示这一页是左页还是右页。
    public nonisolated struct SpreadGeometry: Equatable, Sendable {
        public var outer: DocumentQuad
        public var gutter: GutterLine
        public var isLeft: Bool

        public var pageQuad: DocumentQuad? {
            let pages = outer.split(at: gutter)
            guard pages.count == 2 else { return nil }
            return isLeft ? pages[0] : pages[1]
        }
    }

    /// 裁边编辑器的输入 / 输出：单页是四角；双页是外框 + 中缝。
    public nonisolated struct CropGeometry: Equatable, Sendable {
        public init(quad: DocumentQuad, gutter: GutterLine? = nil) {
            self.quad = quad
            self.gutter = gutter
        }

        public var quad: DocumentQuad
        public var gutter: GutterLine?
    }

    public let id = UUID()
    public private(set) var pages: [DraftPage]
    public var currentIndex = 0
    public var isSaving = false
    public private(set) var isSplitting = false
    public private(set) var didDetectBookSpreads = false
    public var errorMessage: String?
    /// 操作完成的提示（例如「已应用到全部 5 页」），下一次操作时清掉
    public var notice: String?

    private nonisolated static let imageContext = CIContext(options: [.cacheIntermediates: false])

    private enum SaveIssue: Error {
        case obscuredPage(Int)
    }

    /// 拆开的书页是否压平（没有界面开关，测试用来对照压平开 / 关时文字层相同）
    public var flattensBookPages = true

    public init(pageCount: Int, defaultFilter: ScanFilter, loadPage: @escaping (Int) -> ScanReviewImage?) {
        pages = (0..<pageCount).map { index in
            DraftPage(loadOriginal: { loadPage(index) }, processing: .init(filter: defaultFilter))
        }
    }

    public func appendPages(count: Int, defaultFilter: ScanFilter, loadPage: @escaping (Int) -> ScanReviewImage?) {
        guard !isSaving, !isSplitting else { return }
        pages += (0..<count).map { index in
            DraftPage(loadOriginal: { loadPage(index) }, processing: .init(filter: defaultFilter))
        }
    }

    /// 自研相机拍出的页面：保留完整原图，带着检测到的四角（双页带中缝）进入预览。
    public init(captures: [ScanReviewCapture], defaultFilter: ScanFilter) {
        pages = captures.flatMap { capture -> [DraftPage] in
            let load = capture.loadImage
            let processing = DraftPage.Processing(filter: defaultFilter)
            let detection = capture.detection
            let found = detection.status != .notFound && detection.quad.isValid
            switch capture.mode {
            case .bookSpread:
                if found, let gutter = detection.gutter, detection.quad.split(at: gutter).count == 2 {
                    let id = UUID()
                    return [true, false].map { isLeft in
                        let geometry = SpreadGeometry(outer: detection.quad, gutter: gutter, isLeft: isLeft)
                        return DraftPage(loadOriginal: load, processing: processing, spreadID: id, quad: geometry.pageQuad,
                                         spread: geometry, isBookPage: true, autoSplit: false,
                                         detectedQuad: geometry.pageQuad, detectedSpread: geometry)
                    }
                }
                // 没认准中缝：先按外框展平，进入预览时在展平后的跨页上再找一次书脊
                let quad = found ? detection.quad : nil
                return [DraftPage(loadOriginal: load, processing: processing, quad: quad, isBookPage: false,
                                  autoSplit: true, detectedQuad: quad)]
            case .singlePage:
                let quad = found ? detection.quad : nil
                return [DraftPage(loadOriginal: load, processing: processing, quad: quad, isBookPage: found && detection.isBookPage,
                                  autoSplit: false, detectedQuad: quad)]
            }
        }
    }

    public func setFilter(_ filter: ScanFilter, forPageAt index: Int, keepsOriginalColors: Bool = false) {
        guard pages.indices.contains(index), !isSaving, !isSplitting else { return }
        pages[index].processing.filter = filter
        pages[index].processing.keepsOriginalColors = keepsOriginalColors
        errorMessage = nil
        notice = nil
    }

    public func setEdgeCleanup(_ enabled: Bool, forPageAt index: Int) {
        guard pages.indices.contains(index), !isSaving, !isSplitting else { return }
        pages[index].processing.clearsEdges = enabled
        errorMessage = nil
        notice = nil
    }

    public func setStraighten(_ enabled: Bool, forPageAt index: Int) {
        guard pages.indices.contains(index), !isSaving, !isSplitting else { return }
        pages[index].processing.straightens = enabled
        errorMessage = nil
        notice = nil
    }

    /// 把这一页的「去手指 · 净边」「自动摆正」设置用到所有页（滤镜各页保留自己的）
    public func applyPolishToAllPages(from index: Int) {
        guard pages.indices.contains(index), !isSaving, !isSplitting else { return }
        let source = pages[index].processing
        for i in pages.indices {
            pages[i].processing.clearsEdges = source.clearsEdges
            pages[i].processing.straightens = source.straightens
        }
        errorMessage = nil
        func state(_ on: Bool) -> String { on ? "开" : "关" }
        notice = "已应用到全部 \(pages.count) 页：去手指·净边\(state(source.clearsEdges))，自动摆正\(state(source.straightens))。"
    }

    /// nil follows the current document. An explicit toolbar choice persists while editing it.
    private var unifiedBookLayoutOverride: Bool?

    public var unifiesBookLayout: Bool {
        unifiedBookLayoutOverride ?? (
            pages.contains { $0.processing.shouldStraighten }
            || pages.count(where: { $0.processing.filter != .original && Self.isBook($0) }) > 1
        )
    }

    public func setUnifiedBookLayout(_ enabled: Bool) {
        guard !isSaving, !isSplitting else { return }
        unifiedBookLayoutOverride = enabled
        errorMessage = nil
        notice = nil
    }

    public func usesUnifiedBookLayout(for page: DraftPage) -> Bool {
        page.processing.filter != .original && unifiesBookLayout
    }

    /// 25:36 gives the exact 1:1.44 ratio for both preview and saved pixels.
    /// Cap the shared saved canvas at 12 MP. The original is still stored separately.
    nonisolated private static func bookWidth(forLongSide longSide: Int) -> Int {
        let units = min(115, max(1, Int((Double(longSide) / 36).rounded())))
        return units * 25
    }

    public func previewCGImage(for page: DraftPage, using enhancer: any ImageEnhancing) async throws
        -> (image: CGImage, needsRetake: Bool)
    {
        try Task.checkCancellation()
        let layoutWidth = usesUnifiedBookLayout(for: page) ? Self.bookWidth(forLongSide: 1200) : nil
        let flattens = flattensBookPages && Self.canFlattenText(page)
        let scaled = try await Self.prepare(page.loadOriginal(), quad: page.quad, crop: page.crop, maxDimension: 1200)
        let result = try await Self.apply(page.processing, to: scaled, flattenDisplay: flattens,
                                          layoutWidth: layoutWidth, using: enhancer)
        return (result.image, result.needsRetake)
    }

    private nonisolated static func isBook(_ page: DraftPage) -> Bool { page.spreadID != nil || page.isBookPage }

    private nonisolated static func canFlattenText(_ page: DraftPage) -> Bool {
        isBook(page) || (page.autoSplit && page.processing.straightens)
    }

    public var canSplitCurrentPage: Bool {
        pages.indices.contains(currentIndex) && pages[currentIndex].spreadID == nil
    }

    public var canJoinCurrentSpread: Bool {
        guard pages.indices.contains(currentIndex), let id = pages[currentIndex].spreadID else { return false }
        return pages.count(where: { $0.spreadID == id }) == 2
    }

    public func detectBookSpreads() async {
        guard !didDetectBookSpreads, !isSaving, !isSplitting else { return }
        isSplitting = true
        defer { isSplitting = false }

        var reviewed: [DraftPage] = []
        // 每个原页在新列表里的第一个位置（被拆开的跨页指向左页）
        var newIndex: [UUID: Int] = [:]
        for page in pages {
            guard !Task.isCancelled else { return }
            newIndex[page.id] = reviewed.count
            if page.spreadID == nil, page.autoSplit,
               let crops = await Self.detectLandscapeSpread(from: page.loadOriginal(), quad: page.quad) {
                reviewed.append(contentsOf: Self.splitPages(page, into: crops))
            } else {
                reviewed.append(page)
            }
        }
        guard !Task.isCancelled else { return }
        didDetectBookSpreads = true
        if reviewed.count > pages.count {
            // 检测期间用户可能翻了页：按检测结束时正在看的那一页重新定位，不跳回开始时的页
            let viewingID = pages.indices.contains(currentIndex) ? pages[currentIndex].id : nil
            pages = reviewed
            currentIndex = viewingID.flatMap { newIndex[$0] } ?? min(currentIndex, pages.count - 1)
        }
    }

    public func splitCurrentPageAutomatically() async {
        guard canSplitCurrentPage, !isSaving, !isSplitting else { return }
        let page = pages[currentIndex]
        isSplitting = true
        errorMessage = nil
        defer { isSplitting = false }
        do {
            let image = try await Self.prepare(page.loadOriginal(), quad: page.quad, maxDimension: 1600)
            let crops = await Self.detectSpread(in: image)
            try Task.checkCancellation()
            guard let crops else {
                errorMessage = "没有找到可靠的书脊。如果这是跨页，请选择手动拆分。"
                return
            }
            split(page, into: crops)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "无法读取跨页，请重新扫描或从相册导入。"
        }
    }

    public func sourcePreviewCGImage(for page: DraftPage) async throws -> CGImage {
        try await Self.prepare(page.loadOriginal(), quad: page.quad, maxDimension: 1200)
    }

    public func thumbnailCGImage(for page: DraftPage) async throws -> CGImage {
        try Task.checkCancellation()
        let image = try await Self.prepare(page.loadOriginal(), quad: page.quad, crop: page.crop, maxDimension: 180)
        return image
    }

    // MARK: 裁边（始终在完整原图上调整）

    /// 完整原图（摆正、缩小到适合屏幕），裁边编辑器用。
    public func fullOriginalCGImage(for page: DraftPage, maxDimension: CGFloat = 1600) async throws -> CGImage {
        try await Self.prepare(page.loadOriginal(), maxDimension: maxDimension)
    }

    public func cropGeometry(for page: DraftPage) -> CropGeometry {
        if let spread = page.spread { return CropGeometry(quad: spread.outer, gutter: spread.gutter) }
        return CropGeometry(quad: page.quad ?? .full, gutter: nil)
    }

    public func detectedCropGeometry(for page: DraftPage) -> CropGeometry {
        if let spread = page.detectedSpread ?? page.spread { return CropGeometry(quad: spread.outer, gutter: spread.gutter) }
        return CropGeometry(quad: page.detectedQuad ?? .full, gutter: nil)
    }

    /// 应用裁边：单页改四角；双页改外框和中缝（左右两页一起更新）。无效的几何不应用。
    @discardableResult
    public func applyCrop(_ geometry: CropGeometry, toPageWithID id: UUID) -> Bool {
        guard !isSaving, !isSplitting, let index = pages.firstIndex(where: { $0.id == id }), pages[index].canEditCrop,
              geometry.quad.isValid else { return false }
        if let spreadID = pages[index].spreadID, pages[index].spread != nil {
            guard let gutter = geometry.gutter, geometry.quad.split(at: gutter).count == 2 else { return false }
            for i in pages.indices where pages[i].spreadID == spreadID {
                guard var spread = pages[i].spread else { continue }
                spread.outer = geometry.quad
                spread.gutter = gutter
                pages[i].spread = spread
                pages[i].quad = spread.pageQuad
            }
        } else {
            pages[index].quad = geometry.quad == .full ? nil : geometry.quad
        }
        errorMessage = nil
        return true
    }

    public func splitCurrentPageManually(_ page: DraftPage, at position: Double) {
        guard canSplitCurrentPage, pages[currentIndex].id == page.id, !isSaving, !isSplitting,
              (0.10...0.90).contains(position) else { return }
        split(page, into: (HorizontalCrop(start: 0, end: position), HorizontalCrop(start: position, end: 1)))
    }

    public func joinCurrentSpread() {
        guard canJoinCurrentSpread, !isSaving, !isSplitting else { return }
        let page = pages[currentIndex]
        let indices = pages.indices.filter { pages[$0].spreadID == page.spreadID }
        for index in indices.reversed() { pages.remove(at: index) }
        // 相机双页还原成整个外框；按比例拆开的跨页还原成拆之前的那一页
        let quad = page.spread?.outer ?? page.quad
        pages.insert(DraftPage(loadOriginal: page.loadOriginal, processing: page.processing, quad: quad, autoSplit: false,
                               detectedQuad: page.spread?.outer ?? page.detectedQuad), at: indices[0])
        currentIndex = indices[0]
        errorMessage = nil
    }

    private func split(_ page: DraftPage, into crops: (HorizontalCrop, HorizontalCrop)) {
        guard let index = pages.firstIndex(where: { $0.id == page.id }) else { return }
        pages.replaceSubrange(index...index, with: Self.splitPages(page, into: crops))
        currentIndex = index
        errorMessage = nil
    }

    private static func splitPages(_ page: DraftPage, into crops: (HorizontalCrop, HorizontalCrop)) -> [DraftPage] {
        let id = UUID()
        return [crops.0, crops.1].map { crop in
            DraftPage(loadOriginal: page.loadOriginal, processing: page.processing, crop: crop, spreadID: id, quad: page.quad,
                      autoSplit: false, detectedQuad: page.detectedQuad)
        }
    }

    public func deletePage(at index: Int) {
        guard pages.indices.contains(index), !isSaving, !isSplitting else { return }
        pages.remove(at: index)
        currentIndex = min(currentIndex, max(pages.count - 1, 0))
    }

    public func moveCurrentPage(by distance: Int) {
        let destination = currentIndex + distance
        guard pages.indices.contains(destination), !isSaving, !isSplitting else { return }
        pages.swapAt(currentIndex, destination)
        currentIndex = destination
    }

    public nonisolated struct EbookKey: Equatable, Sendable {
        struct Page: Equatable {
            let id: UUID
            let processing: DraftPage.Processing
            let quad: DocumentQuad?
            let crop: HorizontalCrop?
            let flattens: Bool
        }

        let pages: [Page]
        let unifies: Bool
    }

    public var ebookKey: EbookKey {
        EbookKey(pages: pages.map {
            .init(id: $0.id, processing: $0.processing, quad: $0.quad, crop: $0.crop,
                  flattens: flattensBookPages && Self.isBook($0))
        }, unifies: unifiesBookLayout)
    }

    public func makeEbook(
        enhancer: any ImageEnhancing, exporter _: any DocumentExporting,
        recognizer: any ReflowPageRecognizing = EbookClassicRecognizer(),
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        exportsDirectory: URL? = nil,
        progress: @escaping @Sendable (EbookProgress) async -> Void
    ) async throws -> EbookArtifact {
        let source = try await prepareEbook(enhancer: enhancer, recognizer: recognizer,
                                            temporaryDirectory: temporaryDirectory, progress: progress)
        await progress(.reflow(.writingPDF))
        return try await ScanExport.renderEbook(title: "扫描预览", source: source, style: .standard,
                                                exportsDirectory: exportsDirectory)
    }

    public func prepareEbook(
        enhancer: any ImageEnhancing, recognizer: any ReflowPageRecognizing = EbookClassicRecognizer(),
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        progress: @escaping @Sendable (EbookProgress) async -> Void
    ) async throws -> EbookSource {
        try Task.checkCancellation()
        let snapshot = pages
        let flattens = flattensBookPages
        var layout = StorageLayout(unifies: unifiesBookLayout)
        let folder = temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scratch = EbookScratch(folder: folder)

        var sources: [URL] = []
        var recognitionInputs: [EbookRecordingRecognizer.Input] = []
        for (index, page) in snapshot.enumerated() {
            try Task.checkCancellation()
            let original = try await Self.prepare(page.loadOriginal(), quad: page.quad, crop: page.crop)
            let canFlatten = Self.canFlattenText(page)
            let result = try await Self.apply(
                page.processing, to: original, flattenDisplay: flattens && canFlatten,
                layoutWidth: layout.width(for: page, original: original), using: enhancer,
                prepareOCR: true, canFlattenText: canFlatten
            )
            let url = folder.appending(path: "\(index).jpg")
            try await Self.writeEbookPage(result.image, to: url)
            let recognitionURL: URL?
            if let source = result.recognitionSource {
                let input = folder.appending(path: "\(index)-ocr.jpg")
                try await Self.writeEbookPage(source, to: input)
                recognitionURL = input
            } else {
                recognitionURL = nil
            }
            recognitionInputs.append(.init(url: recognitionURL, mapping: result.mapping))
            sources.append(url)
            await progress(.preparing(completed: index + 1, total: snapshot.count))
        }

        let recordingRecognizer = EbookRecordingRecognizer(base: recognizer, inputs: recognitionInputs)
        let book = try await ReflowPipeline(recognizer: recordingRecognizer).prepareReplica(
            sources: sources, progress: { await progress(.reflow($0)) }
        )
        // Rendering only needs the display images. Recognition inputs can go away now.
        for input in recognitionInputs {
            if let url = input.url { try? FileManager.default.removeItem(at: url) }
        }
        return EbookSource(book: book, recognizedPages: await recordingRecognizer.pages, scratch: scratch)
    }

    @concurrent
    private nonisolated static func writeEbookPage(_ image: CGImage, to url: URL) async throws {
        try Task.checkCancellation()
        try ImageFile.write(image, to: url, format: .jpeg)
    }

    /// The book canvas is set by the first filtered page in both save and ebook preview.
    private struct StorageLayout {
        let unifies: Bool
        private var bookWidth: Int?

        init(unifies: Bool) { self.unifies = unifies }

        mutating func width(for page: DraftPage, original: CGImage) -> Int? {
            guard unifies, page.processing.filter != .original else { return nil }
            if bookWidth == nil {
                bookWidth = ScanReviewModel.bookWidth(forLongSide: max(original.width, original.height))
            }
            return bookWidth
        }
    }

    /// 存入文库，并在后台开始 OCR。
    public func save(
        to library: LibraryStore, enhancer: any ImageEnhancing, ocr: ScanOCR, ebook: EbookArtifact? = nil,
        onSaved: (ScanDocument) -> Void = { _ in }
    ) async -> Bool {
        guard !pages.isEmpty, !isSaving, !isSplitting else { return false }
        isSaving = true
        errorMessage = nil
        notice = nil
        defer { isSaving = false }
        let snapshot = pages
        let flattens = flattensBookPages
        var layout = StorageLayout(unifies: unifiesBookLayout)
        do {
            let document = try await library.createDocument(
                pageCount: snapshot.count,
                filterRawValues: snapshot.map { $0.processing.filter.rawValue },
                processPages: { index, original in
                    let page = snapshot[index]
                    let canFlatten = Self.canFlattenText(page)
                    guard page.processing.filter != .original || canFlatten else { return nil }
                    let result = try await Self.apply(
                        page.processing, to: original, flattenDisplay: flattens && canFlatten,
                        layoutWidth: layout.width(for: page, original: original), using: enhancer,
                        prepareOCR: true, canFlattenText: canFlatten
                    )
                    guard !result.needsRetake else { throw SaveIssue.obscuredPage(index) }
                    if page.processing.filter == .original && result.recognitionSource == nil { return nil }
                    guard let mapping = result.mapping else { return LibraryStore.ProcessedPage(image: result.image) }
                    return LibraryStore.ProcessedPage(image: result.image, recognitionSource: result.recognitionSource,
                                                      recognitionMapping: try JSONEncoder().encode(mapping))
                },
                loadPage: { index in
                    let page = snapshot[index]
                    return try await Self.prepare(page.loadOriginal(), quad: page.quad, crop: page.crop)
                }
            )
            if let ebook { ocr.reuseEbookRecognition(ebook.recognizedPages, for: document) }
            if document.pages.contains(where: { $0.recognizedText == nil }) { ocr.enqueue(document.id) }
            onSaved(document)
            return true
        } catch SaveIssue.obscuredPage(let index) {
            currentIndex = index
            errorMessage = "第 \(index + 1) 页的手指压住了正文。请重拍这一页，或关闭「去手指·净边」后保存。"
            return false
        } catch {
            errorMessage = "无法保存文档，请检查可用空间后重试。"
            return false
        }
    }

    /// 保存的识别图始终使用同一份展平彩色底稿。关闭显示展平时，只反向换算文字框。
    @concurrent
    private nonisolated static func apply(
        _ processing: DraftPage.Processing, to image: CGImage, flattenDisplay: Bool, layoutWidth: Int?,
        using enhancer: any ImageEnhancing, prepareOCR: Bool = false, canFlattenText: Bool = false
    ) async throws -> (image: CGImage, needsRetake: Bool, recognitionSource: CGImage?, mapping: PageRecognitionMapping?) {
        try Task.checkCancellation()
        let showsOriginal = processing.filter == .original
        guard !showsOriginal || (prepareOCR && canFlattenText) else { return (image, false, nil, nil) }
        return try autoreleasepool {
            let polishOptions = showsOriginal ? nil : processing.polishOptions
            let polished = try polishOptions.map { try PagePolish().apply(to: image, options: $0) }
            let colorPage = polished?.image ?? image
            var dewarp = Dewarp()
            dewarp.refinesBookBaselines = true
            let flattens = flattenDisplay && !showsOriginal
            let model = flattens || (prepareOCR && canFlattenText) ? dewarp.mapping(for: colorPage) : nil
            try Task.checkCancellation()
            // Both consumers share this remap when the display is flattened.
            let flatColor = try model.map { try dewarp.apply(colorPage, mapping: $0) }
            let displayInput = flattens ? flatColor ?? colorPage : colorPage
            let display = showsOriginal ? image : try enhancer.apply(processing.keepsOriginalColors ? .original : processing.filter, to: displayInput)
            let recognitionSource: CGImage?
            if prepareOCR, let flatColor {
                recognitionSource = flatColor
            } else if prepareOCR && (processing.filter == .blackWhite || (!showsOriginal && layoutWidth != nil)) {
                recognitionSource = colorPage
            } else {
                recognitionSource = nil
            }
            let needsRetake = polished?.needsRetake ?? false
            let inverse = flattens ? nil : model
            if let layoutWidth, !showsOriginal {
                var normalizer = BookLayoutNormalizer(heightToWidth: 1.44, outputWidth: layoutWidth)
                normalizer.correctGlyphAspect = !processing.shouldStraighten
                let page = try normalizer.normalize(.init(display))
                return (page.image, needsRetake, recognitionSource,
                        PageRecognitionMapping(dewarp: nil, placement: page.placement,
                                               inverseDewarp: inverse, canonicalSource: true))
            }
            let mapping = recognitionSource == nil ? nil
                : PageRecognitionMapping(dewarp: nil, placement: nil, inverseDewarp: inverse, canonicalSource: true)
            return (display, needsRetake, recognitionSource, mapping)
        }
    }

    @concurrent
    private nonisolated static func detectLandscapeSpread(from original: ScanReviewImage?, quad: DocumentQuad? = nil) async
        -> (HorizontalCrop, HorizontalCrop)?
    {
        if let quad {
            // 相机双页但没认准中缝：在展平后的外框里找书脊（不看横竖）
            guard let image = try? await prepare(original, quad: quad, maxDimension: 1600) else { return nil }
            return await detectSpread(in: image)
        }
        guard original?.isLandscape == true,
              let image = try? await prepare(original, maxDimension: 1600), image.width > image.height else { return nil }
        return await detectSpread(in: image)
    }

    @concurrent
    private nonisolated static func detectSpread(in image: CGImage) async -> (HorizontalCrop, HorizontalCrop)? {
        let spread = BookSpread()
        guard let result = spread.detect(image), spread.shouldSplit(result) else { return nil }
        let width = Double(image.width)
        let left = HorizontalCrop(start: 0, end: Double(result.left.maxX) / width)
        let right = HorizontalCrop(start: Double(result.right.minX) / width, end: 1)
        return (left, right)
    }

    @concurrent
    public nonisolated static func prepare(
        _ image: ScanReviewImage?, quad: DocumentQuad? = nil, crop: HorizontalCrop? = nil, maxDimension: CGFloat? = nil
    ) async throws -> CGImage {
        try Task.checkCancellation()
        guard let image else { throw ScanError.processingFailed }
        let source = image.image
        let orientation = Int32(image.orientation.rawValue)
        var input = CIImage(cgImage: source).oriented(forExifOrientation: orientation)
        var rectified = false
        if let quad, quad != .full {
            // 透视展平：四角在摆正后的原图上（归一化、原点左下，正好是 CoreImage 的坐标系）
            guard quad.isValid else { throw ScanError.noDocumentFound }
            let extent = input.extent
            func pixels(_ p: CGPoint) -> CGPoint {
                CGPoint(x: extent.minX + p.x * extent.width, y: extent.minY + p.y * extent.height)
            }
            let filter = CIFilter.perspectiveCorrection()
            filter.inputImage = input
            filter.crop = true
            filter.topLeft = pixels(quad.topLeft); filter.topRight = pixels(quad.topRight)
            filter.bottomRight = pixels(quad.bottomRight); filter.bottomLeft = pixels(quad.bottomLeft)
            guard let output = filter.outputImage, !output.extent.isEmpty,
                  output.extent.width <= extent.width * 3, output.extent.height <= extent.height * 3 else {
                throw ScanError.processingFailed
            }
            input = output.transformed(by: CGAffineTransform(translationX: -output.extent.minX, y: -output.extent.minY))
            rectified = true
        }
        let bounds = crop?.bounds(in: input.extent) ?? input.extent
        guard bounds.width >= 1 else { throw ScanError.processingFailed }
        let scale = min(1, (maxDimension ?? .infinity) / max(bounds.width, bounds.height))
        if orientation == 1, scale == 1, !rectified {
            guard crop != nil else { return source }
            guard let result = source.cropping(to: bounds) else { throw ScanError.processingFailed }
            return result
        }
        let scaled = input.cropped(to: bounds).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let result = imageContext.createCGImage(scaled, from: scaled.extent.integral) else {
            throw ScanError.processingFailed
        }
        return result
    }
}

/// Uses the same classic OCR configuration as the library recognizer.
public nonisolated struct EbookClassicRecognizer: ReflowPageRecognizing {
    public init() {}
    @concurrent
    public func recognize(_ image: CGImage) async throws -> [RecognizedText.Line] {
        try await VisionTextRecognizer(classicMaximumDimension: 3_200)
            .recognize(image, languages: ReflowOCR.languages).lines
    }
}

/// Records display-aligned boxes for both reflow and subsequent library save.
private actor EbookRecordingRecognizer: ReflowPageRecognizing {
    public struct Input: Sendable {
        let url: URL?
        let mapping: PageRecognitionMapping?
    }

    public let base: any ReflowPageRecognizing
    public let inputs: [Input]
    public private(set) var pages: [RecognizedText] = []

    public init(base: any ReflowPageRecognizing, inputs: [Input]) {
        self.base = base
        self.inputs = inputs
    }

    public func recognize(_ image: CGImage) async throws -> [RecognizedText.Line] {
        let input = inputs[pages.count]
        let source = try input.url.map { try ImageFile.load($0) } ?? image
        let result = RecognizedText(lines: try await base.recognize(source))
        let display = input.mapping?.apply(to: result) ?? result
        pages.append(display)
        return display.lines
    }
}


public nonisolated struct ScanReviewImage: Sendable {
    public let image: CGImage
    public let orientation: CGImagePropertyOrientation

    fileprivate var isLandscape: Bool {
        orientation.rawValue >= 5 ? image.height > image.width : image.width > image.height
    }

    public init(_ image: CGImage, orientation: CGImagePropertyOrientation = .up) {
        self.image = image
        self.orientation = orientation
    }
}

public struct ScanReviewCapture {
    let detection: PageDetection
    let mode: ScanCaptureMode
    let loadImage: () -> ScanReviewImage?

    public init(detection: PageDetection, mode: ScanCaptureMode, loadImage: @escaping () -> ScanReviewImage?) {
        self.detection = detection
        self.mode = mode
        self.loadImage = loadImage
    }
}
