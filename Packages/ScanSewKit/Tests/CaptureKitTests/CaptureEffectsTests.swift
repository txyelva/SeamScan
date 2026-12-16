import CaptureKit
import CoreGraphics
import Foundation
import Testing

struct CaptureEffectsTests {
    @Test func roundedShadowExpandsCanvasAndRetainsTransparentPixels() throws {
        let image = try fixture()
        let rounded = try #require(CaptureEffects.render(image, corner: 12, shadow: 0, sRGB: true))
        let shadow = try #require(CaptureEffects.render(image, corner: 12, shadow: 6, sRGB: true))
        #expect(shadow.width == image.width + 36)
        #expect(shadow.height == image.height + 36)
        #expect(try alpha(rounded, x: 0, y: 0) == 0)
        #expect(try alpha(shadow, x: 0, y: 0) == 0)
        #expect(try alpha(shadow, x: 34, y: 34) == 255)
        let shadowAlpha = try (5...15).map { try alpha(shadow, x: 34, y: $0) }
        #expect(shadowAlpha.contains { $0 > 0 && $0 < 255 })
    }

    @Test func convertsDisplayP3ToSRGB() throws {
        let image = try fixture()
        let result = try #require(CaptureEffects.render(image, corner: 0, shadow: 0, sRGB: true))
        #expect(result.colorSpace?.name == CGColorSpace.sRGB)
        #expect(CaptureEffects.render(image, corner: 0, shadow: 0, sRGB: false)?.colorSpace?.name
                == CGColorSpace.displayP3)
    }

    private func fixture() throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0.25, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        return try #require(context.makeImage())
    }

    private func alpha(_ image: CGImage, x: Int, y: Int) throws -> UInt8 {
        let data = try #require(image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        return bytes[y * image.bytesPerRow + x * 4 + 3]
    }
}
