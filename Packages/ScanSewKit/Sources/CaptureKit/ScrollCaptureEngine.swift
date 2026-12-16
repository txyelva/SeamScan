import CoreGraphics
import Foundation
import StitchKit

public struct ScrollFrame: Sendable {
    public let image: CGImage
    public let timestamp: Double

    public init(image: CGImage, timestamp: Double) {
        self.image = image
        self.timestamp = timestamp
    }
}

public actor ScrollCaptureEngine {
    public enum StopReason: Sendable {
        case sizeChanged, frameLimit, streamEnded

        public var message: String {
            switch self {
            case .sizeChanged: "画面大小变了，已保留目前的内容"
            case .frameLimit: "已达到关键帧上限，已保留目前的内容"
            case .streamEnded: "屏幕采集已结束，已保留目前的内容"
            }
        }
    }

    public struct Result: Sendable {
        public let keyframeURLs: [URL]
        public let analysis: StitchAnalysis
        public let analysisDuration: Duration
    }

    public struct Update: Sendable {
        public let count: Int
        public let strip: CGImage?
        public let lostTrack: Bool
        public let stopReason: StopReason?
    }

    private let stitcher: KeyframeStitcher
    private let mask: NoiseMask
    private let limit: Int
    private var throttle = FrameThrottle()
    private var size: CGSize?
    private var tail: CGImage?
    private var count = 0
    private var closed = false
    private var stopReason: StopReason?

    public init(directory: URL, mask: NoiseMask, options: StitchOptions = StitchOptions(), frameLimit: Int = 600) {
        stitcher = KeyframeStitcher(workingDirectory: directory, options: options)
        self.mask = mask
        limit = min(600, max(1, frameLimit))
    }

    /// Called by the live bounded stream or directly by an offline replay.
    public func ingest(_ frame: ScrollFrame) throws -> Update? {
        guard !closed, stopReason == nil else { return nil }
        let image = frame.image
        let incomingSize = CGSize(width: image.width, height: image.height)
        guard size == nil || size == incomingSize else {
            stopReason = .sizeChanged
            return update()
        }
        size = incomingSize
        // Keep the latest same-size frame, including samples dropped by the throttle.
        tail = image
        guard throttle.shouldSample(at: frame.timestamp) else { return nil }
        let contentWidth = max(1, image.width - mask.rightColumns)
        let signatureImage = image.cropping(to: CGRect(x: 0, y: 0, width: contentWidth, height: image.height)) ?? image
        guard try !throttle.isDuplicate(signatureImage) else { return nil }
        let detection = try mask.apply(to: image)
        switch try stitcher.append(frame: image, analysisFrame: detection) {
        case .skipped:
            return update()
        case .lostTrack:
            return update(lost: true)
        case .keyframe(let index):
            count = index + 1
            if count >= limit { stopReason = .frameLimit }
            let analysis = try stitcher.finish().analysis
            let bottom = min(image.height - 1, analysis.fixedRegions.bottom)
            let advance = analysis.overlaps.last?.offset ?? image.height
            let rows = min(image.height - bottom, max(1, advance))
            let piece = image.cropping(to: CGRect(x: 0, y: image.height - bottom - rows,
                                                 width: image.width, height: rows))
            let strip = try piece.map {
                let scale = min(1, 124 / Double($0.width), 220 / Double($0.height))
                let width = max(1, Int(Double($0.width) * scale))
                let height = max(1, Int(Double($0.height) * scale))
                return try ImageScaling.resize($0, to: CGSize(width: width, height: height))
            }
            return update(strip: strip)
        }
    }

    public func finish() async throws -> Result {
        guard !closed else { throw CancellationError() }
        closed = true
        if let tail, count < limit {
            _ = try stitcher.appendFinal(frame: tail, analysisFrame: mask.apply(to: tail))
        }
        tail = nil
        let urls = try stitcher.finish().keyframeURLs
        let source = MaskedFileImageSource(urls, mask: mask)
        let clock = ContinuousClock()
        let start = clock.now
        let analysis = try await StitchPipeline().analyze(source, options: stitcher.options)
        return Result(keyframeURLs: urls, analysis: analysis, analysisDuration: start.duration(to: clock.now))
    }

    private func update(strip: CGImage? = nil, lost: Bool = false) -> Update {
        Update(count: count, strip: strip, lostTrack: lost, stopReason: stopReason)
    }
}
