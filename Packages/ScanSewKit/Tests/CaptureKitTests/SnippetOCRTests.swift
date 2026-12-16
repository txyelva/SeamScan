import CaptureKit
import Foundation
import CoreGraphics
import CoreText
import Testing

struct SnippetOCRTests {
    @Test func smartFormatting() {
        let text = "苹果\n截图\n\nHello\nVision\n, OCR"
        #expect(SnippetOCR.format(text, as: .original) == text)
        #expect(SnippetOCR.format(text, as: .merged) == "苹果截图Hello Vision, OCR")
    }

    @Test func visionRecognizesEnglishAndChinese() async throws {
        let context = try #require(CGContext(data: nil, width: 900, height: 260, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 260))
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Regular" as CFString, 62, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        for (index, row) in ["苹果截图 Hello", "本机识别 Vision"].enumerated() {
            context.textPosition = CGPoint(x: 35, y: 165 - 90 * index)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: row, attributes: attributes)), context)
        }
        let image = try #require(context.makeImage())
        let original = try await SnippetOCR().recognize(image)
        #expect(original.contains("苹果") && original.contains("识别"), "\(original)")
        #expect(original.contains("Hello") && original.contains("Vision"), "\(original)")
        #expect(original.contains("\n"))
        #expect(!SnippetOCR.format(original, as: .merged).contains("\n"))
    }
}
