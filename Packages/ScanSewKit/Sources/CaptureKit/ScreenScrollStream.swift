#if os(macOS)
import CoreGraphics
import CoreMedia
import CoreVideo
import Dispatch
import Foundation
import ScreenCaptureKit

@MainActor
public struct ScreenScrollStream {
    public let frames: AsyncStream<ScrollFrame>
    private let stream: SCStream
    private let output: Output

    public init(region: DisplayRect, excluding windowIDs: Set<CGWindowID>) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
            throw CaptureSession.Failure.missingDisplay
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter {
            windowIDs.contains($0.windowID) || $0.owningApplication?.processID == ownPID
        })
        let config = SCStreamConfiguration()
        config.sourceRect = region.pixelAlignedLocalPointRect
        config.width = Int(region.pixelRect.width)
        config.height = Int(region.pixelRect.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 3
        config.showsCursor = false

        let (frames, continuation) = AsyncStream.makeStream(of: ScrollFrame.self, bufferingPolicy: .bufferingNewest(1))
        let output = Output(continuation)
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "ScanSew.scroll.frames"))
        try await stream.startCapture()
        self.frames = frames
        self.output = output
        self.stream = stream
    }

    public func stop() async {
        output.continuation.finish()
        try? await stream.stopCapture()
    }

    private final class Output: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
        let continuation: AsyncStream<ScrollFrame>.Continuation

        init(_ continuation: AsyncStream<ScrollFrame>.Continuation) { self.continuation = continuation }

        func stream(_ stream: SCStream, didStopWithError error: any Error) { continuation.finish() }

        func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                    of type: SCStreamOutputType) {
            guard type == .screen, sample.isValid,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int,
                  status == SCFrameStatus.complete.rawValue,
                  let buffer = sample.imageBuffer else { return }
            guard let image = Self.copyFrame(buffer) else { return }
            continuation.yield(ScrollFrame(image: image, timestamp: sample.presentationTimeStamp.seconds))
        }

        private static func copyFrame(_ buffer: CVPixelBuffer) -> CGImage? {
            guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let width = CVPixelBufferGetWidth(buffer)
            let height = CVPixelBufferGetHeight(buffer)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            // The engine can retain the tail while matching. Keep ScreenCaptureKit's three surfaces reusable.
            guard let base = CVPixelBufferGetBaseAddress(buffer),
                  let bytes = CFDataCreate(nil, base.assumingMemoryBound(to: UInt8.self), stride * height),
                  let provider = CGDataProvider(data: bytes) else { return nil }
            let colorSpace = CVImageBufferGetColorSpace(buffer)?.takeUnretainedValue()
                ?? CGColorSpace(name: CGColorSpace.sRGB)!
            let bitmap = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue))
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                           space: colorSpace, bitmapInfo: bitmap, provider: provider,
                           decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }
}
#endif
