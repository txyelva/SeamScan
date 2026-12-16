import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Testing
@testable import ScanKit

@Suite("文档四角与透视")
struct DocumentDetectorTests {
    @Test("合成斜拍纸张可自动定位，校正后四条边内侧为白纸且保留角标")
    func correctSyntheticDocument() async throws {
        let sheetWidth = 720
        let sheetHeight = 900
        let sheet = try #require(CGContext(data: nil, width: sheetWidth, height: sheetHeight, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        sheet.setFillColor(gray: 1, alpha: 1)
        sheet.fill(CGRect(x: 0, y: 0, width: sheetWidth, height: sheetHeight))
        let markers: [(x: CGFloat, y: CGFloat, rgb: [Int])] = [
            (0.1, 0.9, [255, 0, 0]), (0.9, 0.9, [0, 255, 0]),
            (0.9, 0.1, [0, 0, 255]), (0.1, 0.1, [255, 255, 0]),
        ]
        for marker in markers {
            let color = marker.rgb.map { CGFloat($0) / 255 }
            sheet.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
            sheet.fill(CGRect(x: marker.x * CGFloat(sheetWidth) - 25, y: marker.y * CGFloat(sheetHeight) - 31,
                              width: 50, height: 62))
        }
        // Add dark text-like lines so the fixture has the structure of a real page.
        sheet.setFillColor(gray: 0.12, alpha: 1)
        for row in 0..<9 {
            sheet.fill(CGRect(x: 140, y: 700 - row * 52, width: 380 - (row % 3) * 40, height: 9))
        }

        let size = CGSize(width: 960, height: 1100)
        let projection = CIFilter.perspectiveTransform()
        projection.inputImage = CIImage(cgImage: try #require(sheet.makeImage()))
        projection.topLeft = CGPoint(x: 190, y: 990)
        projection.topRight = CGPoint(x: 755, y: 935)
        projection.bottomRight = CGPoint(x: 885, y: 175)
        projection.bottomLeft = CGPoint(x: 90, y: 100)
        let extent = CGRect(origin: .zero, size: size)
        let desk = CIImage(color: CIColor(red: 0.15, green: 0.15, blue: 0.15)).cropped(to: extent)
        let projected = try #require(projection.outputImage)
        let photo = try #require(CIContext().createCGImage(projected.composited(over: desk), from: extent))

        let detector = VisionDocumentDetector()
        let detected = try #require(try await detector.detectQuad(in: photo))
        for (actual, expected) in [(detected.topLeft, projection.topLeft), (detected.topRight, projection.topRight),
                                   (detected.bottomRight, projection.bottomRight), (detected.bottomLeft, projection.bottomLeft)] {
            #expect(abs(actual.x - expected.x / size.width) < 0.025)
            #expect(abs(actual.y - expected.y / size.height) < 0.025)
        }

        let corrected = try detector.perspectiveCorrect(photo, quad: detected)
        func pixel(atX x: CGFloat, y: CGFloat) throws -> [UInt8] {
            try ScanKitTests.pixel(corrected, x: Int(x * CGFloat(corrected.width)),
                                   y: Int((1 - y) * CGFloat(corrected.height)))
        }
        for marker in markers {
            let actual = try pixel(atX: marker.x, y: marker.y)
            for (channel, expected) in zip(actual, marker.rgb) {
                #expect(abs(Int(channel) - expected) < 25)
            }
        }
        for (x, y) in [(0.025, 0.025), (0.975, 0.025), (0.975, 0.975), (0.025, 0.975),
                       (0.5, 0.025), (0.025, 0.5), (0.975, 0.5), (0.5, 0.975)] {
            let color = try pixel(atX: x, y: y)
            #expect(color.prefix(3).allSatisfy { $0 > 235 })
        }
    }

    @Test("少字纸页仍可从大矩形轮廓定位四角")
    func findsPlainPaperOutline() async throws {
        let width = 450, height = 600
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.65, green: 0.64, blue: 0.60, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let corners = [
            CGPoint(x: 30, y: 555), CGPoint(x: 400, y: 572),
            CGPoint(x: 427, y: 40), CGPoint(x: 48, y: 22),
        ]
        context.setFillColor(red: 0.99, green: 0.98, blue: 0.96, alpha: 1)
        context.addLines(between: corners)
        context.closePath()
        context.fillPath()
        context.setFillColor(gray: 0.1, alpha: 1)
        for row in 0..<5 {
            context.fill(CGRect(x: 68, y: 510 - row * 21, width: 110 - row * 8, height: 3))
        }
        let image = try #require(context.makeImage())
        let detected = try #require(await VisionDocumentDetector().detectRectangularPage(in: image))
        let result = [detected.topLeft, detected.topRight, detected.bottomRight, detected.bottomLeft]
        for (actual, expected) in zip(result, corners) {
            #expect(abs(actual.x - expected.x / CGFloat(width)) < 0.04)
            #expect(abs(actual.y - expected.y / CGFloat(height)) < 0.04)
        }
    }

    @Test("自动找角忽略覆盖约四分之一画面的页脚文字区域")
    func rejectsPartialPageSuggestion() {
        let footer = DocumentQuad(topLeft: CGPoint(x: 0.006, y: 0.26),
                                  topRight: CGPoint(x: 0.994, y: 0.255),
                                  bottomRight: CGPoint(x: 1, y: 0.008),
                                  bottomLeft: CGPoint(x: 0.014, y: 0.008))
        #expect(footer.isValid)
        #expect(VisionDocumentDetector.suggestedPageArea(footer) == nil)
        #expect(VisionDocumentDetector.suggestedPageArea(.full) == 1)
    }

    @Test("交叉和重合的四角会被拒绝")
    func invalidQuad() throws {
        let detector = VisionDocumentDetector()
        let image = ScanKitTests.blankPage()
        var crossed = DocumentQuad.full
        (crossed.topRight, crossed.bottomRight) = (crossed.bottomRight, crossed.topRight)
        #expect(!crossed.isValid)
        #expect(throws: ScanError.noDocumentFound) { try detector.perspectiveCorrect(image, quad: crossed) }
        var collapsed = DocumentQuad.full
        collapsed.topLeft = collapsed.topRight
        #expect(!collapsed.isValid)
        #expect(try detector.perspectiveCorrect(image, quad: .full) === image)
    }
}
