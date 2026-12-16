import CoreGraphics
import StitchKit

/// The rightmost columns affect matching only. Rendering always uses the original.
public struct NoiseMask: Sendable {
    public var rightColumns: Int

    public init(rightColumns: Int) { self.rightColumns = max(0, rightColumns) }

    public func apply(to image: CGImage) throws -> CGImage {
        let columns = min(rightColumns, image.width - 1)
        guard columns > 0 else { return image }
        let edge = image.width - columns
        guard let strip = image.cropping(to: CGRect(x: edge - 1, y: 0, width: 1, height: image.height)),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw StitchError.renderFailed }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(strip, in: CGRect(x: edge, y: 0, width: columns, height: image.height))
        guard let result = context.makeImage() else { throw StitchError.renderFailed }
        return result
    }
}
