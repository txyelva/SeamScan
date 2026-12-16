import CoreGraphics

/// 检测阶段的全部结果（原图像素）。和用户的拼缝修改合在一起就能算出 `StitchPlan`。
/// 可以持久化，用于「重新编辑上次的长图」。
public struct StitchAnalysis: Equatable, Codable, Sendable {
    /// The transform from the original inputs to the pixel space of imageSizes and overlaps.
    public internal(set) var inputGeometry: [StitchInputGeometry] = []
    public var imageSizes: [CGSize]
    public var fixedRegions: FixedRegions
    /// `overlaps[i]` 是第 i 张与第 i+1 张之间的结果，数量 = 图片数 - 1。
    public var overlaps: [OverlapResult]
    /// 左右两侧位置固定的竖向侧栏（Duo 侧栏）。普通竖屏截图为 `.none`。
    public var sideRails: FixedSideRails = .none

    public init(imageSizes: [CGSize], fixedRegions: FixedRegions, overlaps: [OverlapResult]) {
        self.imageSizes = imageSizes
        self.fixedRegions = fixedRegions
        self.overlaps = overlaps
    }

    public init(imageSizes: [CGSize], fixedRegions: FixedRegions, overlaps: [OverlapResult], sideRails: FixedSideRails) {
        self.init(imageSizes: imageSizes, fixedRegions: fixedRegions, overlaps: overlaps)
        self.sideRails = sideRails
    }

    enum CodingKeys: String, CodingKey {
        case imageSizes, fixedRegions, overlaps, sideRails, inputGeometry
    }

    /// 侧栏之前编码的 JSON（收件箱、直播扩展）没有 `sideRails`，缺少时视为没有侧栏。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        imageSizes = try container.decode([CGSize].self, forKey: .imageSizes)
        fixedRegions = try container.decode(FixedRegions.self, forKey: .fixedRegions)
        overlaps = try container.decode([OverlapResult].self, forKey: .overlaps)
        inputGeometry = try container.decodeIfPresent([StitchInputGeometry].self, forKey: .inputGeometry) ?? []
        sideRails = try container.decodeIfPresent(FixedSideRails.self, forKey: .sideRails) ?? .none
    }
}

/// 由检测结果计算拼接方案。纯函数、无 I/O，已实现并有单元测试（StitchPlannerTests）。
///
/// 结构：第 0 张的固定顶栏 → 每张图的可滚动区域（在重叠区内的 cutPosition 处切换到下一张）→ 最后一张的固定底栏。
public enum StitchPlanner {
    public static func makePlan(
        _ analysis: StitchAnalysis,
        overrides: [Int: SeamOverride] = [:],
        lowConfidenceThreshold: Double = 0.6
    ) throws -> StitchPlan {
        try makePlan(analysis, overrides: overrides, cuts: [:], lowConfidenceThreshold: lowConfidenceThreshold)
    }

    /// 同上，另外可以对某些拼缝分别指定「上一张保留到哪行、下一张从哪行开始」（编辑页双侧拖动）。
    /// 有 `cuts[i]` 的拼缝只改在哪里切换，对齐（`SeamMarker.overlap`）照旧；同时有 `overrides[i].cutPosition` 时以 `cuts[i]` 为准。
    /// 手动指定时可以越过固定区域（含识别出的悬浮栏），让用户把栏拉回长图：
    /// `upperEnd` 夹到 [这张图尚未输出部分的起点, 这张图的高度]（半开区间的末端，不会倒置），
    /// `lowerStart` 夹到 [0, 下一张高度 − 固定底]，遇到下一条自动缝时再保留至少一行。
    public static func makePlan(
        _ analysis: StitchAnalysis,
        overrides: [Int: SeamOverride] = [:],
        cuts: [Int: SeamCut],
        lowConfidenceThreshold: Double = 0.6
    ) throws -> StitchPlan {
        try makePlan(analysis, overrides: overrides, cuts: cuts, railMode: .singleChrome,
                     lowConfidenceThreshold: lowConfidenceThreshold)
    }

    /// 同上，另外指定检测到侧栏时的处理方式（`SideRailMode`）。没有侧栏时三种模式结果相同。
    /// - `keepOriginal`：与没有侧栏时完全相同；
    /// - `cropRail`：画布宽度为内容列宽，每段只取内容列（`sourceRect.minX` = 左侧栏宽）；
    /// - `singleChrome`：拼接段与 `keepOriginal` 相同，另外在侧栏列上加 `railPatches`
    ///   （第一张的侧栏上段、最后一张某一行的贯通填充、最后一张的侧栏下段）。
    /// 拼缝、固定区域、各段的行都不受模式影响，编辑页切换模式时拼缝位置不变。
    public static func makePlan(
        _ analysis: StitchAnalysis,
        overrides: [Int: SeamOverride] = [:],
        cuts: [Int: SeamCut] = [:],
        railMode: SideRailMode,
        lowConfidenceThreshold: Double = 0.6
    ) throws -> StitchPlan {
        let sizes = analysis.imageSizes
        guard let first = sizes.first else { throw StitchError.notEnoughImages }
        guard analysis.overlaps.count == sizes.count - 1 else { throw StitchError.notEnoughImages }
        let width = Int(first.width)
        guard sizes.allSatisfy({ Int($0.width) == width }) else { throw StitchError.mismatchedWidths }

        let top = analysis.fixedRegions.top
        let bottom = analysis.fixedRegions.bottom
        guard top >= 0, bottom >= 0,
              sizes.allSatisfy({ top + bottom < Int($0.height) })
        else { throw StitchError.invalidFixedRegions }

        let rails = analysis.sideRails
        let columns = rails.contentColumns(width: width)
        let hasRails = !rails.isEmpty && rails.leftWidth >= 0 && rails.rightWidth >= 0
            && rails.leftWidth + rails.rightWidth < width
        let mode = hasRails ? railMode : .keepOriginal
        let canvasColumns = mode == .cropRail ? columns : 0..<width

        func scrollEnd(_ i: Int) -> Int { Int(sizes[i].height) - bottom }
        func scrollHeight(_ i: Int) -> Int { scrollEnd(i) - top }
        func rect(_ y: Int, _ h: Int) -> CGRect {
            CGRect(x: canvasColumns.lowerBound, y: y, width: canvasColumns.count, height: h)
        }

        let automaticCuts = analysis.overlaps.enumerated().map { i, detected in
            let override = overrides[i]
            let offset = min(max(override?.offset ?? detected.offset, 0), scrollHeight(i))
            let overlap = max(0, min(scrollHeight(i) - offset, scrollHeight(i + 1)))
            let fraction = min(max(override?.cutPosition ?? 0.5, 0), 1)
            return (offset: offset, upperEnd: top + offset + Int((Double(overlap) * fraction).rounded()))
        }

        var segments: [StitchSegment] = []
        var seams: [SeamMarker] = []
        var destinationY = 0

        if top > 0 {
            segments.append(StitchSegment(sourceIndex: 0, sourceRect: rect(0, top), destinationY: 0))
            destinationY = top
        }

        var start = top // 当前图片尚未输出部分的起点（该图自身坐标）
        for i in 0..<(sizes.count - 1) {
            let detected = analysis.overlaps[i]
            let override = overrides[i]
            let (offset, upperEnd) = automaticCuts[i]
            let cut = cuts[i]
            let cutInUpper = cut.map { min(max($0.upperEnd, start), Int(sizes[i].height)) }
                ?? max(upperEnd, start)

            let height = cutInUpper - start
            if height > 0 {
                segments.append(StitchSegment(sourceIndex: i, sourceRect: rect(start, height), destinationY: destinationY))
                destinationY += height
            }
            let effective = OverlapResult(offset: offset, confidence: override?.offset == nil ? detected.confidence : 1)
            seams.append(SeamMarker(
                index: i,
                canvasY: destinationY,
                overlap: effective,
                isLowConfidence: effective.confidence < lowConfidenceThreshold
            ))
            // 上一张第 y 行 ↔ 下一张第 y - offset 行
            if let cut {
                var limit = scrollEnd(i + 1)
                if automaticCuts.indices.contains(i + 1), cuts[i + 1] == nil {
                    limit = min(limit, max(0, automaticCuts[i + 1].upperEnd - 1))
                }
                start = min(max(cut.lowerStart, 0), limit)
            } else {
                start = max(cutInUpper - offset, top)
            }
        }

        let last = sizes.count - 1
        let lastHeight = scrollEnd(last) - start
        if lastHeight > 0 {
            segments.append(StitchSegment(sourceIndex: last, sourceRect: rect(start, lastHeight), destinationY: destinationY))
            destinationY += lastHeight
        }
        if bottom > 0 {
            segments.append(StitchSegment(sourceIndex: last, sourceRect: rect(scrollEnd(last), bottom), destinationY: destinationY))
            destinationY += bottom
        }

        var plan = StitchPlan(
            canvasSize: CGSize(width: canvasColumns.count, height: destinationY),
            fixedRegions: analysis.fixedRegions,
            segments: segments,
            seams: seams,
            railPatches: mode == .singleChrome ? railPatches(rails, sizes: sizes, canvasHeight: destinationY) : []
        )
        plan.inputGeometry = analysis.inputGeometry
        return plan
    }

    /// 「单份侧栏」的贴片：每条侧栏自上而下三段——第一张 [0, splitY)、最后一张第 fillRow 行重复、
    /// 最后一张 [splitY, 高)，下段的底边与长图底边对齐。长图比一屏还短（手动切换行）时下段从上段末尾开始、在底边截断。
    /// 先列出取自最后一张的贴片，渲染时少读一次图。
    static func railPatches(_ rails: FixedSideRails, sizes: [CGSize], canvasHeight: Int) -> [RailPatch] {
        guard let firstSize = sizes.first, let lastSize = sizes.last, canvasHeight > 0 else { return [] }
        let width = Int(firstSize.width)
        let last = sizes.count - 1
        let firstHeight = Int(firstSize.height), lastHeight = Int(lastSize.height)
        var fromLast: [RailPatch] = [], fromFirst: [RailPatch] = []
        let placed: [(SideRail, Int, Bool)] = [
            rails.left.map { ($0, 0, true) },
            rails.right.map { ($0, width - $0.width, false) },
        ].compactMap { $0 }
        for (rail, x, left) in placed where rail.width > 0 {
            let inset = min(max(rail.edgeInset ?? 0, 0), rail.width / 2)
            let cleanWidth = rail.width - inset
            let cleanX = x + (left ? inset : 0)
            let split = min(max(rail.splitY, 0), min(firstHeight, lastHeight))
            let topHeight = min(split, canvasHeight)
            let bottomY = max(topHeight, canvasHeight - (lastHeight - split))
            let bottomHeight = canvasHeight - bottomY
            let fillRow = min(max(rail.fillRow, 0), lastHeight - 1)
            if bottomY > topHeight {
                fromLast.append(RailPatch(
                    kind: .repeatRow, sourceIndex: last, sourceRect: CGRect(x: cleanX, y: fillRow, width: cleanWidth, height: 1),
                    destinationX: cleanX, destinationY: topHeight, height: bottomY - topHeight
                ))
            }
            if bottomHeight > 0 {
                fromLast.append(RailPatch(
                    kind: .copy, sourceIndex: last, sourceRect: CGRect(x: cleanX, y: split, width: cleanWidth, height: bottomHeight),
                    destinationX: cleanX, destinationY: bottomY, height: bottomHeight
                ))
            }
            // 只重建滚动条覆盖的窄边，用紧邻的干净背景取样，避免把滚动条带进任何一段。
            if inset > 0 {
                let edgeX = left ? x : x + cleanWidth
                let sampleX = left ? cleanX : edgeX - inset
                fromLast.append(RailPatch(
                    kind: .repeatRow, sourceIndex: last, sourceRect: CGRect(x: sampleX, y: fillRow, width: inset, height: 1),
                    destinationX: edgeX, destinationY: 0, height: canvasHeight
                ))
            }
            if topHeight > 0 {
                fromFirst.append(RailPatch(
                    kind: .copy, sourceIndex: 0, sourceRect: CGRect(x: cleanX, y: 0, width: cleanWidth, height: topHeight),
                    destinationX: cleanX, destinationY: 0, height: topHeight
                ))
            }
        }
        return fromLast + fromFirst
    }
}
