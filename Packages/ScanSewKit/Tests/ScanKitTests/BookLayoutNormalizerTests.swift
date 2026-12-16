import CoreGraphics
import Testing
@testable import ScanKit

struct BookLayoutNormalizerTests {
    @Test("同批开本用中位数，或按指定尺寸；画幅、红框和页码不被裁切")
    func normalizesPageSizesWithoutCropping() throws {
        let sizes = [CGSize(width: 200, height: 260), CGSize(width: 240, height: 360), CGSize(width: 280, height: 476)]
        let images = try sizes.map { size in
            let ctx = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                             bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.setFillColor(red: 0.7, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: 8))
            ctx.fill(CGRect(x: size.width - 16, y: size.height - 15, width: 16, height: 15))
            return try #require(ctx.makeImage())
        }
        let pages = images.map { BookLayoutNormalizer.Page($0, style: .artwork) }
        let median = try BookLayoutNormalizer().normalize(pages)
        #expect(median.allSatisfy { $0.image.width == 240 && $0.image.height == 360 })
        let fixed = try BookLayoutNormalizer(heightToWidth: 1.44, outputWidth: 400).normalize(pages)
        for result in fixed {
            let placement = result.placement
            #expect(result.image.width == 400 && result.image.height == 576)
            #expect(placement.imageRect.midX == 200 && abs(placement.imageRect.midY - 288) < 1e-8)
            #expect(placement.glyphScale == 1)
            let pixels = RGBAImage(result.image)
            let box = placement.outputRect(forSourceRect: CGRect(x: placement.inputSize.width - 12, y: 2, width: 5, height: 5))
            let sample = (Int(box.midY) * pixels.width + Int(box.midX)) * 4
            #expect(pixels.pixels[sample] > pixels.pixels[sample + 1] + 50)
            let fullBox = placement.outputBox(forSourceBox: CGRect(x: 0, y: 0, width: 1, height: 1))
            #expect(fullBox.minX >= 0 && fullBox.minY >= 0 && fullBox.maxX <= 1 && fullBox.maxY <= 1)
        }
    }

    @Test("偏心正文与靠边页码共同居中，源页四角仍在画布内")
    func centersTheTextEnvelope() throws {
        let ctx = try #require(CGContext(data: nil, width: 200, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        ctx.setFillColor(gray: 0, alpha: 1)
        for y in stride(from: 172, through: 236, by: 16) {
            ctx.fill(CGRect(x: 30, y: 300 - y, width: 100, height: 4))
        }
        ctx.fill(CGRect(x: 90, y: 268, width: 12, height: 10))
        let image = try #require(ctx.makeImage())
        let layout = BookLayoutNormalizer(heightToWidth: 1.44, outputWidth: 400)
        let output = try layout.normalize(.init(image, style: .text))
        let ink = output.placement.outputRect(forSourceRect: CGRect(x: 30, y: 22, width: 100, height: 214))
        #expect(abs(ink.midX - 200) <= 1)
        #expect(abs(ink.midY - 288) <= 1)
        #expect(ink.minX >= 28 && ink.minY >= 576 * 0.055)
        #expect(CGRect(x: 0, y: 0, width: 400, height: 576).insetBy(dx: -0.001, dy: -0.001)
            .contains(output.placement.imageRect))
    }

}
