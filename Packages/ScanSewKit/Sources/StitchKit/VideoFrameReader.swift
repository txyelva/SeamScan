import AVFoundation
import CoreGraphics
import CoreImage

/// 从录屏视频里按时间顺序读取抽样帧。消费者读完当前帧后才解码下一帧。
public struct VideoFrameReader: Sendable {
    public var maxFramesPerSecond: Double = 15
    /// 像素坐标，原点在按视频方向旋转后的画面左上角。
    public var cropRect: CGRect?

    public init() {}

    public func frames(from url: URL) -> AsyncThrowingStream<(image: CGImage, timestamp: Double), Error> {
        let decoder = Decoder(url: url, framesPerSecond: maxFramesPerSecond, cropRect: cropRect)
        return AsyncThrowingStream(unfolding: { try await decoder.next() })
    }

    @concurrent
    public func stitch(
        from url: URL, in directory: URL, options: StitchOptions = StitchOptions(),
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> IncrementalStitchResult {
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        let stitcher = KeyframeStitcher(workingDirectory: directory, options: options)
        var lastFrame: CGImage?
        for try await (image, seconds) in frames(from: url) {
            try Task.checkCancellation()
            lastFrame = nil
            _ = try autoreleasepool { try stitcher.append(frame: image, timestamp: seconds) }
            lastFrame = image
            if duration.isFinite, duration > 0 {
                progress?(min(max(seconds / duration, 0), 1))
            }
        }
        guard let lastFrame else { throw StitchError.notEnoughImages }
        try stitcher.appendFinal(frame: lastFrame)
        let result = try stitcher.finish()
        progress?(1)
        return result
    }

    private actor Decoder {
        let url: URL
        let interval: Double
        let cropRect: CGRect?
        let context = CIContext(options: [.cacheIntermediates: false])
        var reader: AVAssetReader?
        var output: AVAssetReaderTrackOutput?
        var transform = CGAffineTransform.identity
        var nextTimestamp = -Double.infinity
        var finished = false

        init(url: URL, framesPerSecond: Double, cropRect: CGRect?) {
            self.url = url
            interval = framesPerSecond.isFinite && framesPerSecond > 0 ? 1 / framesPerSecond : 1 / 15
            self.cropRect = cropRect
        }

        func next() async throws -> (image: CGImage, timestamp: Double)? {
            guard !finished else { return nil }
            try Task.checkCancellation()
            if reader == nil { try await start() }
            guard let reader, let output else { throw StitchError.renderFailed }

            // 保留抽样间隙内的最后一帧，视频结束时补上精确的结尾。
            var tail: CMSampleBuffer?
            while let sample = output.copyNextSampleBuffer() {
                if Task.isCancelled {
                    reader.cancelReading()
                    throw CancellationError()
                }
                let seconds = sample.presentationTimeStamp.seconds
                guard seconds.isFinite else { continue }
                if seconds + 0.000_001 >= nextTimestamp {
                    nextTimestamp = seconds + interval
                    return try autoreleasepool { try image(from: sample) }
                }
                tail = sample
            }
            finished = true
            guard reader.status == .completed else { throw reader.error ?? StitchError.renderFailed }
            return try tail.map { sample in try autoreleasepool { try image(from: sample) } }
        }

        private func start() async throws {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw StitchError.notEnoughImages
            }
            transform = try await track.load(.preferredTransform)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            )
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw StitchError.renderFailed }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? StitchError.renderFailed }
            self.reader = reader
            self.output = output
        }

        private func image(from sample: CMSampleBuffer) throws -> (image: CGImage, timestamp: Double) {
            guard let buffer = sample.imageBuffer else { throw StitchError.renderFailed }
            let oriented = CIImage(cvPixelBuffer: buffer).transformed(by: transform)
            let bounds = oriented.extent.integral
            let region: CGRect
            if let cropRect {
                region = CGRect(
                    x: bounds.minX + cropRect.minX, y: bounds.maxY - cropRect.maxY,
                    width: cropRect.width, height: cropRect.height
                ).integral.intersection(bounds)
            } else {
                region = bounds
            }
            guard !region.isEmpty, let image = context.createCGImage(oriented, from: region) else {
                throw StitchError.renderFailed
            }
            return (image, sample.presentationTimeStamp.seconds)
        }
    }
}
