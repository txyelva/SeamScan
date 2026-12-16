import Foundation
import CoreGraphics
import StitchKit

struct FrameThrottle {
    private var lastSample: Double?
    private var lastSignature: UInt64?

    mutating func shouldSample(at timestamp: Double) -> Bool {
        if let lastSample, timestamp - lastSample < 0.080 - 0.000_001 { return false }
        lastSample = timestamp
        return true
    }

    mutating func isDuplicate(_ image: CGImage) throws -> Bool {
        let sample = try ImageScaling.resize(image, to: CGSize(width: 24, height: 32))
        guard let data = sample.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
        var signature: UInt64 = 14695981039346656037
        for row in 0..<sample.height {
            for column in 0..<(sample.width * 4) {
                signature = (signature ^ UInt64(bytes[row * sample.bytesPerRow + column])) &* 1099511628211
            }
        }
        defer { lastSignature = signature }
        return signature == lastSignature
    }
}
