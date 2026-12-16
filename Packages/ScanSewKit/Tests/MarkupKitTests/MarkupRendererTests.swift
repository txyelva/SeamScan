import CoreGraphics
import ImageIO
import Foundation
import MarkupKit
import Testing

struct MarkupRendererTests {
    private let ink = MarkupColor(red: 215, green: 45, blue: 30)

    @Test func sixToolsRenderInExpectedRegions() throws {
        let context = try #require(CGContext(data: nil, width: 480, height: 270, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0.96, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 480, height: 270))
        for x in stride(from: 225, to: 355, by: 3) {
            context.setFillColor(gray: 0.25, alpha: 1)
            context.fill(CGRect(x: x, y: 83, width: 1, height: 38))
        }
        let base = try #require(context.makeImage())
        let items: [(MarkupItem, CGRect)] = [
            (.rect(bounds: CGRect(x: 28, y: 30, width: 104, height: 56), color: ink, lineWidth: 5),
             CGRect(x: 22, y: 24, width: 120, height: 70)),
            (.arrow(start: CGPoint(x: 175, y: 72), end: CGPoint(x: 275, y: 32), color: ink, lineWidth: 5),
             CGRect(x: 165, y: 20, width: 120, height: 66)),
            (.text(origin: CGPoint(x: 305, y: 38), text: "截图 Hello", color: ink, fontSize: 24),
             CGRect(x: 300, y: 32, width: 175, height: 48)),
            (.counter(center: CGPoint(x: 61, y: 166), number: 1, color: ink, radius: 20),
             CGRect(x: 37, y: 142, width: 48, height: 48)),
            (.mosaic(points: [CGPoint(x: 230, y: 169), CGPoint(x: 350, y: 169)], radius: 18),
             CGRect(x: 220, y: 146, width: 140, height: 44)),
            (.highlight(bounds: CGRect(x: 32, y: 219, width: 190, height: 19),
                        color: MarkupColor(red: 255, green: 222, blue: 0)),
             CGRect(x: 28, y: 215, width: 200, height: 26))
        ]
        let renderer = MarkupRenderer()
        let reference = try renderer.render(MarkupDocument(baseImage: base))
        let result = try renderer.render(MarkupDocument(baseImage: base, items: items.map(\.0)))
        for (item, region) in items {
            let before = try bytes(reference, in: region)
            let after = try bytes(result, in: region)
            #expect(zip(before, after).filter { $0 != $1 }.count > 200, "\(item)")
        }
        let text = try bytes(result, in: items[2].1)
        let badge = try bytes(result, in: CGRect(x: 50, y: 151, width: 22, height: 29))
        #expect(text.contains(45))
        #expect(badge.contains(255))
        #expect(badge.contains(45))
        let crop = try renderer.render(MarkupDocument(baseImage: base, items: items.map(\.0)), crop: items[0].1)
        #expect(crop.width == 120 && crop.height == 70)
        if let path = ProcessInfo.processInfo.environment["SCANSEW_MARKUP_SAMPLE"] {
            let output = try #require(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                                      "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(output, result, nil)
            #expect(CGImageDestinationFinalize(output))
        }
    }

    @Test func historyAndCoordinates() {
        let one = MarkupItem.counter(center: CGPoint(x: 10, y: 15), number: 1, color: ink, radius: 8)
        let two = one.moved(dx: 30, dy: 0)
        var history = MarkupHistory()
        history.apply([one])
        #expect(history.nextCounter == 2)
        history.apply([one, two])
        history.undo()
        #expect(history.items == [one] && history.canRedo)
        history.redo()
        #expect(history.items == [one, two])
        history.undo()
        history.apply([])
        #expect(!history.canRedo && history.nextCounter == 1)
        let mapping = MarkupCoordinates(frame: CGRect(x: 3, y: 5, width: 100, height: 80),
                                        pixels: CGSize(width: 200, height: 160))
        let point = mapping.imagePoint(CGPoint(x: 8, y: 12.5))
        #expect(point == CGPoint(x: 10, y: 15))
        #expect(one.hits(point, tolerance: 2))
        #expect(!two.hits(point, tolerance: 2))
    }

    private func bytes(_ image: CGImage, in rect: CGRect) throws -> [UInt8] {
        let crop = try #require(image.cropping(to: rect))
        let data = try #require(crop.dataProvider?.data)
        let pointer = try #require(CFDataGetBytePtr(data))
        return (0..<crop.height).flatMap { row in
            Array(UnsafeBufferPointer(start: pointer + row * crop.bytesPerRow, count: crop.width * 4))
        }
    }
}
