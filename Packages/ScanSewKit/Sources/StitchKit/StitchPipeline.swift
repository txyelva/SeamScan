import CoreGraphics
import Foundation
import SharedKit

/// 把检测器、规划器、渲染器串起来。界面层只和它打交道。
public struct StitchPipeline: Sendable {
    public var fixedRegionDetector: any FixedRegionDetecting
    public var overlapDetector: any OverlapDetecting
    public var renderer: any StitchRendering
    /// 用多少张图检测固定区域（均匀抽样），避免 300 张全部载入。
    public var fixedRegionSampleCount = 8
    /// 每条拼缝最多在原图上验证几个候选
    public var candidateLimit = 6
    /// 左右固定侧栏检测（Duo 侧栏）
    public var sideRailDetector = SideRailDetector()

    public init(
        fixedRegionDetector: any FixedRegionDetecting = RowSignatureFixedRegionDetector(),
        overlapDetector: any OverlapDetecting = RowSignatureOverlapDetector(),
        renderer: any StitchRendering = CoreGraphicsStitchRenderer()
    ) {
        self.fixedRegionDetector = fixedRegionDetector
        self.overlapDetector = overlapDetector
        self.renderer = renderer
    }

    /// 检测：固定区域 + 每对相邻图片的偏移。结果是原图像素。
    /// - Parameter progress: 0...1，回调可能在任意线程。
    @concurrent
    public func analyze(
        _ source: any StitchImageSource,
        options: StitchOptions = StitchOptions(),
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> StitchAnalysis {
        guard options.direction == .vertical else { throw StitchError.notImplemented("横向拼接") }
        guard source.count >= 1 else { throw StitchError.notEnoughImages }

        let sizes = try (0..<source.count).map { try source.pixelSize(at: $0) }
        let sourceWidth = Int(sizes[0].width)
        if !sizes.allSatisfy({ Int($0.width) == sourceWidth }) {
            let alignment = try HorizontalAligner.geometry(source, sizes: sizes, minimumOverlap: options.minimumOverlap)
            let aligned = AlignedImageSource(base: source, geometry: alignment.entries)
            let alignedSizes = try (0..<source.count).map { try aligned.pixelSize(at: $0) }
            var result: StitchAnalysis
            if alignment.matched {
                result = try await analyze(aligned, options: options, progress: progress)
                for index in result.overlaps.indices {
                    let overlap = result.overlaps[index]
                    if let shift = alignment.entries[index + 1].pairShiftY,
                       overlap.confidence >= options.lowConfidenceThreshold, abs(overlap.offset - shift) > 2 {
                        let fixed = result.fixedRegions.top + result.fixedRegions.bottom
                        result.overlaps[index] = OverlapResult(offset: Int(alignedSizes[index].height) - fixed, confidence: 0)
                    }
                }
            } else {
                result = StitchAnalysis(imageSizes: alignedSizes, fixedRegions: .none, overlaps: alignedSizes.dropLast().map {
                    OverlapResult(offset: Int($0.height), confidence: 0)
                })
                progress?(1)
            }
            result.inputGeometry = alignment.entries
            return result
        }

        // 0. 左右固定侧栏（Duo 侧栏）：之后的固定栏、重叠、悬浮栏检测都只在中间的内容列里做。
        //    普通竖屏截图检测不到侧栏，内容列就是整行，与原来完全相同。
        var rails = FixedSideRails.none
        let indices = Self.sampleIndices(count: source.count, samples: fixedRegionSampleCount)
        var fullSamples: [LumaPlane] = []
        if options.detectSideRails, source.count >= 2 {
            fullSamples = try indices.map { try LumaPlane(source.fullResolutionAnalysisImage(at: $0)) }
            rails = sideRailDetector.detect(in: fullSamples)
        }
        let columns = rails.contentColumns(width: sourceWidth)
        func contentPlane(_ index: Int) throws -> LumaPlane {
            try LumaPlane(source.fullResolutionAnalysisImage(at: index)).cropped(columns: columns)
        }

        let analysisWidth = min(options.analysisWidth, columns.count)
        let scale = Double(columns.count) / Double(analysisWidth)

        // 1. 固定区域
        var fixed = FixedRegions.none
        if let manual = options.manualFixedRegions {
            fixed = manual
        } else if options.detectFixedRegions, source.count >= 2 {
            // 用原图分辨率检测：固定区域只需逐行比较、很快，而且结果直接是像素级精确的。
            // 每张图读入后立即转成灰度（原图 RGBA 的 1/4），8 张 1179×2556 约 24 MB。
            let samples = fullSamples.isEmpty
                ? try indices.map { try contentPlane($0) }
                : fullSamples.map { $0.cropped(columns: columns) }
            fullSamples = []
            fixed = try fixedRegionDetector.detect(in: samples)
        }
        fullSamples = []
        let analysisMinimumOverlap = max(1, Int((Double(options.minimumOverlap) / scale).rounded()))
        let window = Int(scale.rounded(.up)) + 2
        let context = PairContext(analysisWidth: analysisWidth, scale: scale, window: window,
                                  minimumOverlap: analysisMinimumOverlap, candidateLimit: candidateLimit)
        // 悬浮 / 半透明条只在自动检测固定区域时识别；手动指定固定区域时以用户为准
        let findsOverlays = options.detectOverlayBands && options.manualFixedRegions == nil && options.detectFixedRegions

        // 2. 相邻偏移：粗检测（分析图）→ 精修（原图）。同一时间只持有两张原图的灰度图。
        var overlaps: [OverlapResult] = []
        var measurements: [OverlayBands.Measurement?] = []
        if source.count >= 2 {
            var upper = try contentPlane(0)
            var upperAnalysis = try upper.scaled(toWidth: analysisWidth)
            for i in 1..<source.count {
                try Task.checkCancellation()
                let lower = try contentPlane(i)
                let lowerAnalysis = try lower.scaled(toWidth: analysisWidth)
                let overlap = try overlapDetector.pairOverlap(upper: upper, lower: lower, upperAnalysis: upperAnalysis,
                                                              lowerAnalysis: lowerAnalysis, fixed: fixed, context: context)
                overlaps.append(overlap)
                if findsOverlays {
                    measurements.append(try measureOverlays(
                        upper: upper, lower: lower, upperAnalysis: upperAnalysis, lowerAnalysis: lowerAnalysis,
                        fixed: fixed, overlap: overlap, context: context, threshold: options.lowConfidenceThreshold,
                        minimumOverlap: options.minimumOverlap
                    ))
                }
                upper = lower
                upperAnalysis = lowerAnalysis
                progress?(Double(i) / Double(source.count - 1))
            }
        }

        // 3. 悬浮 / 半透明条：测出了栏，而且现有结果会把栏夹进长图中间、或有拼缝拿不准时，
        //    并入固定区域后重新计算各条拼缝（只有这时才会多读一遍图）。现有结果已经避开栏时保持不变。
        if let extended = OverlayBands.combine(measurements.compactMap { $0 }, fixed: fixed, height: Int(sizes.map(\.height).min() ?? 0)),
           OverlayBands.needsBands(StitchAnalysis(imageSizes: sizes, fixedRegions: fixed, overlaps: overlaps),
                                   bands: extended, lowConfidenceThreshold: options.lowConfidenceThreshold) {
            let firstPass = overlaps
            var banded: [OverlapResult] = []
            var upper = try contentPlane(0)
            var upperAnalysis = try upper.scaled(toWidth: analysisWidth)
            for i in 1..<source.count {
                try Task.checkCancellation()
                let lower = try contentPlane(i)
                let lowerAnalysis = try lower.scaled(toWidth: analysisWidth)
                let overlap = try overlapDetector.pairOverlap(upper: upper, lower: lower, upperAnalysis: upperAnalysis,
                                                              lowerAnalysis: lowerAnalysis, fixed: extended, context: context)
                banded.append(OverlayBands.saferOf(overlap, firstPass: firstPass[i - 1], upperScroll: upper.height - extended.top - extended.bottom,
                                                   lowConfidenceThreshold: options.lowConfidenceThreshold))
                upper = lower
                upperAnalysis = lowerAnalysis
            }
            // 测出的栏要让结果变好才采用：至少一条拼缝可信，且可信的拼缝不比原来少。
            // 否则栏多半是量错了（例如周期内容按错开一个周期的位移去量），并入固定区域会把真实内容当成栏裁掉
            if OverlayBands.confirms(banded, over: firstPass, lowConfidenceThreshold: options.lowConfidenceThreshold) {
                fixed = extended
                overlaps = banded
            }
        }
        progress?(1)
        return StitchAnalysis(imageSizes: sizes, fixedRegions: fixed, overlaps: overlaps, sideRails: rails)
    }

    /// 用一对图量悬浮栏：先用正常结果的位移；正常结果不可信时（栏把重叠区搅乱了），
    /// 两侧各让出 `OverlayBands.zoneFraction` 屏高再找一次位移，只用于测量。
    /// 这样仍量不出时（滑动超过半屏：两侧各让出 25% 后中间没有真实重叠），改用最长连续干净匹配带（`CleanBandSearch`）。
    func measureOverlays(
        upper: LumaPlane, lower: LumaPlane, upperAnalysis: LumaPlane, lowerAnalysis: LumaPlane,
        fixed: FixedRegions, overlap: OverlapResult, context: PairContext, threshold: Double, minimumOverlap: Int
    ) throws -> OverlayBands.Measurement? {
        if let measured = try zoneMeasurement(upper: upper, lower: lower, upperAnalysis: upperAnalysis, lowerAnalysis: lowerAnalysis,
                                              fixed: fixed, overlap: overlap, context: context, threshold: threshold) {
            return measured
        }
        guard overlap.confidence < threshold,
              let match = CleanBandSearch.search(upper: upper, lower: lower, fixed: fixed, minimumOverlap: minimumOverlap),
              match.confidence >= threshold else { return nil }
        return CleanBandSearch.measure(upper: upper, lower: lower, fixed: fixed, match: match)
    }

    func zoneMeasurement(
        upper: LumaPlane, lower: LumaPlane, upperAnalysis: LumaPlane, lowerAnalysis: LumaPlane,
        fixed: FixedRegions, overlap: OverlapResult, context: PairContext, threshold: Double
    ) throws -> OverlayBands.Measurement? {
        let upperScroll = upper.height - fixed.top - fixed.bottom
        if overlap.confidence >= threshold, overlap.offset < upperScroll {
            return OverlayBands.measure(upper: upper, lower: lower, fixed: fixed, shift: overlap.offset)
        }
        let zone = Int(Double(min(upper.height, lower.height)) * OverlayBands.zoneFraction)
        let generous = FixedRegions(top: max(fixed.top, zone), bottom: max(fixed.bottom, zone))
        let retry = try overlapDetector.pairOverlap(upper: upper, lower: lower, upperAnalysis: upperAnalysis,
                                                    lowerAnalysis: lowerAnalysis, fixed: generous, context: context)
        guard retry.confidence >= threshold, retry.offset < upper.height - generous.top - generous.bottom else { return nil }
        return OverlayBands.measure(upper: upper, lower: lower, fixed: fixed, shift: retry.offset)
    }

    /// 把分析图上的粗结果换算回原图并精修。
    static func refine(
        _ coarse: OverlapResult, upper: LumaPlane, lower: LumaPlane, upperAnalysis: LumaPlane,
        analysisFixed: FixedRegions, fixed: FixedRegions, scale: Double, window: Int
    ) -> OverlapResult {
        let upperScroll = upper.height - fixed.top - fixed.bottom
        let analysisScroll = upperAnalysis.height - analysisFixed.top - analysisFixed.bottom
        // 粗检测说「不重叠」：保持全部内容
        if coarse.offset >= analysisScroll {
            return OverlapResult(offset: upperScroll, confidence: coarse.confidence)
        }
        let center = min(Int((Double(coarse.offset) * scale).rounded()), upperScroll - 1)
        guard let refined = OffsetRefiner.refine(upper: upper, lower: lower, fixed: fixed, around: center, window: window) else {
            return OverlapResult(offset: center, confidence: min(coarse.confidence, 0.5))
        }
        // 原图上仍对不齐（动态内容、半透明栏透出内容等），降低置信度
        let pixelConfidence = RowSignatureOverlapDetector.ramp(refined.cost, from: 12, to: 2)
        return OverlapResult(offset: refined.offset, confidence: min(coarse.confidence, pixelConfidence))
    }

    public func plan(
        _ analysis: StitchAnalysis,
        overrides: [Int: SeamOverride] = [:],
        options: StitchOptions = StitchOptions()
    ) throws -> StitchPlan {
        let plan = try StitchPlanner.makePlan(analysis, overrides: overrides, railMode: options.sideRailMode,
                                              lowConfidenceThreshold: options.lowConfidenceThreshold)
        let pixels = Int(plan.canvasSize.width * plan.canvasSize.height)
        guard pixels <= options.maximumOutputPixels else { throw StitchError.outputTooLarge(pixels: pixels) }
        return plan
    }

    /// 同 `plan(_:overrides:options:)`，另外可以对拼缝分别指定上一张保留到哪行、下一张从哪行开始（见 `SeamCut`）。
    public func plan(
        _ analysis: StitchAnalysis,
        overrides: [Int: SeamOverride] = [:],
        cuts: [Int: SeamCut],
        options: StitchOptions = StitchOptions()
    ) throws -> StitchPlan {
        let plan = try StitchPlanner.makePlan(analysis, overrides: overrides, cuts: cuts, railMode: options.sideRailMode,
                                              lowConfidenceThreshold: options.lowConfidenceThreshold)
        let pixels = Int(plan.canvasSize.width * plan.canvasSize.height)
        guard pixels <= options.maximumOutputPixels else { throw StitchError.outputTooLarge(pixels: pixels) }
        return plan
    }

    static func sampleIndices(count: Int, samples: Int) -> [Int] {
        guard count > samples else { return Array(0..<count) }
        return (0..<samples).map { Int((Double($0) * Double(count - 1) / Double(samples - 1)).rounded()) }
    }
}

/// 一对图的检测参数（分析图尺寸、精修窗口等），两轮检测共用。
struct PairContext {
    var analysisWidth: Int
    var scale: Double
    var window: Int
    var minimumOverlap: Int
    var candidateLimit: Int
}

extension OverlapDetecting {
    /// 一对相邻截图：粗检测（分析图）→ 原图验证 / 精修。结果是原图像素，`fixed` 是原图上的固定区域。
    func pairOverlap(
        upper: LumaPlane, lower: LumaPlane, upperAnalysis: LumaPlane, lowerAnalysis: LumaPlane,
        fixed: FixedRegions, context: PairContext
    ) throws -> OverlapResult {
        // 分析图上多排除半行，避免缩小时与内容混在一起的边界行干扰比较
        let analysisFixed = FixedRegions(
            top: Int((Double(fixed.top) / context.scale).rounded(.up)),
            bottom: Int((Double(fixed.bottom) / context.scale).rounded(.up))
        )
        if let provider = self as? any OverlapCandidateProviding {
            // 多候选：逐个在原图上验证，选不出唯一答案时保留整屏（宁可重复，不丢内容）
            let candidates = try provider.candidateOffsets(
                upper: upperAnalysis, lower: lowerAnalysis, fixed: analysisFixed,
                minimumOverlap: context.minimumOverlap, limit: context.candidateLimit
            )
            let upperScroll = upper.height - fixed.top - fixed.bottom
            let verified = candidates.compactMap { coarseOffset in
                CandidateVerifier.verify(
                    upper: upper, lower: lower, fixed: fixed,
                    center: min(Int((Double(coarseOffset) * context.scale).rounded()), upperScroll - 1), window: context.window
                )
            }
            return CandidateVerifier.decide(verified, upperScroll: upperScroll, window: context.window) { best in
                CandidateVerifier.shapeRepeats(upper: upper, lower: lower, fixed: fixed, offset: best.offset, window: context.window)
            }
        }
        let coarse = try detectOverlap(upper: upperAnalysis, lower: lowerAnalysis, fixed: analysisFixed,
                                       minimumOverlap: context.minimumOverlap)
        return StitchPipeline.refine(coarse, upper: upper, lower: lower, upperAnalysis: upperAnalysis,
                                     analysisFixed: analysisFixed, fixed: fixed, scale: context.scale, window: context.window)
    }
}
