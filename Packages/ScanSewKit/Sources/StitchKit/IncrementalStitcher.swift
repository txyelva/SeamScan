import CoreGraphics
import Foundation
import SharedKit

/// 逐帧拼接：用于「录屏转长图」（M3-1）和「滚动截长图」直播扩展（M3-2）。
///
/// 设计要点（直播扩展只有约 50 MB 内存）：
/// - 每来一帧，只和「上一张保留的关键帧」的分析图比较；
/// - 位移足够大（新内容达到可滚动区域的一定比例）时才保留为新关键帧，原尺寸帧立刻写到 `workingDirectory`，内存里不留；
/// - 结束时得到磁盘上的关键帧 + `StitchAnalysis`，交给主 App 的同一个编辑页，复用截图拼接的全部能力。
public protocol IncrementalStitching: AnyObject {
    /// - Parameters:
    ///   - frame: 原尺寸帧
    ///   - timestamp: 秒
    func append(frame: CGImage, timestamp: Double) throws -> FrameDecision
    func finish() throws -> IncrementalStitchResult
}

public enum FrameDecision: Equatable, Sendable {
    /// 与上一关键帧几乎相同（没滚动或滚动太少），丢弃
    case skipped
    /// 保留为第 n 个关键帧
    case keyframe(index: Int)
    /// 找不到重叠。保留当前帧，拼缝标橙，避免省略内容。
    case lostTrack
}

public struct IncrementalStitchResult: Sendable {
    public var keyframeURLs: [URL]
    public var analysis: StitchAnalysis

    public init(keyframeURLs: [URL], analysis: StitchAnalysis) {
        self.keyframeURLs = keyframeURLs
        self.analysis = analysis
    }
}

public final class KeyframeStitcher: IncrementalStitching {
    public let workingDirectory: URL
    public let options: StitchOptions
    public let overlapDetector: any OverlapDetecting

    public init(
        workingDirectory: URL,
        options: StitchOptions = StitchOptions(),
        overlapDetector: any OverlapDetecting = RowSignatureOverlapDetector()
    ) {
        self.workingDirectory = workingDirectory
        self.options = options
        self.overlapDetector = overlapDetector
    }

    private var keyframeURLs: [URL] = []
    private var sizes: [CGSize] = []
    private var overlaps: [OverlapResult] = []
    private var fixed: FixedRegions?
    private var previous: LumaPlane?
    private var previousFull: LumaPlane?

    public func append(frame: CGImage, timestamp: Double) throws -> FrameDecision {
        try append(frame, analysisFrame: nil, minimumAdvance: 0.4)
    }

    /// 保留录屏结尾不足 40% 的最后一小段滚动。
    @discardableResult
    public func appendFinal(frame: CGImage) throws -> FrameDecision {
        try append(frame, analysisFrame: nil, minimumAdvance: 0)
    }

    /// A preprocessed frame may drive matching while only the original is persisted.
    public func append(frame: CGImage, analysisFrame: CGImage) throws -> FrameDecision {
        try append(frame, analysisFrame: analysisFrame, minimumAdvance: 0.4)
    }

    public func appendFinal(frame: CGImage, analysisFrame: CGImage) throws -> FrameDecision {
        try append(frame, analysisFrame: analysisFrame, minimumAdvance: 0)
    }

    public func finish() throws -> IncrementalStitchResult {
        guard !keyframeURLs.isEmpty else { throw StitchError.notEnoughImages }
        return IncrementalStitchResult(
            keyframeURLs: keyframeURLs,
            analysis: StitchAnalysis(
                imageSizes: sizes, fixedRegions: fixed ?? options.manualFixedRegions ?? .none, overlaps: overlaps
            )
        )
    }

    private func append(_ frame: CGImage, analysisFrame: CGImage?, minimumAdvance: Double) throws -> FrameDecision {
        let size = CGSize(width: frame.width, height: frame.height)
        guard sizes.first.map({ $0 == size }) ?? true else { throw StitchError.mismatchedWidths }
        guard options.direction == .vertical, options.analysisWidth > 0 else {
            throw StitchError.renderFailed
        }
        let full = try LumaPlane(analysisFrame ?? frame)
        guard full.width == frame.width, full.height == frame.height else { throw StitchError.mismatchedWidths }
        let sample = try full.scaled(toWidth: options.analysisWidth)
        guard let previous, let previousURL = keyframeURLs.last else {
            let decision = try retain(frame, sample: sample, overlap: nil)
            if analysisFrame != nil { previousFull = full }
            return decision
        }
        guard sample != previous else { return .skipped }

        let scale = Double(full.width) / Double(sample.width)
        let detector = RowSignatureFixedRegionDetector()
        let knownFixed = fixed ?? options.manualFixedRegions
        if let knownFixed {
            guard knownFixed.top >= 0, knownFixed.bottom >= 0,
                  knownFixed.top < full.height, knownFixed.bottom < full.height - knownFixed.top
            else { throw StitchError.invalidFixedRegions }
        }
        let sampleFixed = try knownFixed.map { scaled($0, by: scale) }
            ?? (options.detectFixedRegions ? detector.detect(in: [previous, sample]) : .none)
        let coarse = try detectOverlap(previous, sample, fixed: sampleFixed, scale: scale)
        let scrollHeight = previous.height - sampleFixed.top - sampleFixed.bottom
        guard coarse.offset > 0, Double(coarse.offset) >= Double(scrollHeight) * minimumAdvance else {
            return .skipped
        }

        let prior = try previousFull ?? LumaPlane(ImageFile.load(previousURL))
        let resolvedFixed = try knownFixed
            ?? (options.detectFixedRegions ? detector.detect(in: [prior, full]) : .none)
        let analysisFixed = scaled(resolvedFixed, by: scale)
        let match = analysisFixed == sampleFixed
            ? coarse
            : try detectOverlap(previous, sample, fixed: analysisFixed, scale: scale)
        let overlap = StitchPipeline.refine(
            match, upper: prior, lower: full, upperAnalysis: previous,
            analysisFixed: analysisFixed, fixed: resolvedFixed, scale: scale,
            window: Int(scale.rounded(.up)) + 2
        )
        guard overlap.offset > 0 else { return .skipped }
        if analysisFrame != nil, overlap.confidence < options.lowConfidenceThreshold,
           match.offset >= previous.height - analysisFixed.top - analysisFixed.bottom {
            return .lostTrack
        }
        let decision = try retain(frame, sample: sample, overlap: overlap)
        if analysisFrame != nil { previousFull = full }
        fixed = resolvedFixed
        return match.offset >= previous.height - analysisFixed.top - analysisFixed.bottom
            ? .lostTrack : decision
    }

    private func detectOverlap(
        _ previous: LumaPlane, _ next: LumaPlane, fixed: FixedRegions, scale: Double
    ) throws -> OverlapResult {
        try overlapDetector.detectOverlap(
            upper: previous, lower: next, fixed: fixed,
            minimumOverlap: max(1, Int((Double(options.minimumOverlap) / scale).rounded()))
        )
    }

    private func scaled(_ fixed: FixedRegions, by scale: Double) -> FixedRegions {
        FixedRegions(
            top: Int((Double(fixed.top) / scale).rounded(.up)),
            bottom: Int((Double(fixed.bottom) / scale).rounded(.up))
        )
    }

    private func retain(_ frame: CGImage, sample: LumaPlane, overlap: OverlapResult?) throws -> FrameDecision {
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        let index = keyframeURLs.count
        let url = workingDirectory.appending(path: "frame-\(index).png")
        try ImageFile.write(frame, to: url, format: .png)
        keyframeURLs.append(url)
        sizes.append(CGSize(width: frame.width, height: frame.height))
        if let overlap { overlaps.append(overlap) }
        previous = sample
        return .keyframe(index: index)
    }
}
