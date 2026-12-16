import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import ScanKit

@Suite("扫描处理")
struct ScanKitTests {
    static func blankPage(width: Int = 200, height: Int = 280) -> CGImage {
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(gray: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    @Test("原色滤镜原样返回")
    func originalFilterIsIdentity() throws {
        let image = Self.blankPage()
        let result = try CoreImageEnhancer().apply(.original, to: image)
        #expect(result.width == image.width && result.height == image.height)
    }

    @Test("其他滤镜输出尺寸不变", arguments: [ScanFilter.enhanced, .grayscale, .blackWhite])
    func filtersKeepSize(filter: ScanFilter) throws {
        let image = Self.blankPage()
        let result = try CoreImageEnhancer().apply(filter, to: image)
        #expect(result.width == image.width && result.height == image.height)
    }

    @Test("黑白与增强压平纸面阴影并保留深色笔画")
    func documentShadow() throws {
        let width = 320
        let height = 160
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(gray: 0.90, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(gray: 0.42, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        ctx.setFillColor(gray: 0.06, alpha: 1)
        ctx.fill(CGRect(x: 35, y: 77, width: 70, height: 6))
        let image = try #require(ctx.makeImage())
        let enhancer = CoreImageEnhancer()
        for filter in [ScanFilter.enhanced, .blackWhite] {
            let output = try enhancer.apply(filter, to: image)
            #expect(try Self.red(output, x: 60, y: 40) > 230)
            #expect(try Self.red(output, x: 260, y: 40) > 230)
            #expect(try Self.red(output, x: 60, y: 80) < 100)
        }
    }

    static func red(_ image: CGImage, x: Int, y: Int) throws -> UInt8 {
        try pixel(image, x: x, y: y)[0]
    }

    static func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let ctx = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return rgba
    }

    @Test("识别 Core Text 绘制的中英混排文字")
    func recognizesChineseAndEnglish() async throws {
        let ctx = try #require(CGContext(data: nil, width: 960, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 960, height: 720))
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 72, nil)
        let string = NSAttributedString(string: "扫描测试 ScanSew 2026", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        ctx.textPosition = CGPoint(x: 50, y: 550)
        CTLineDraw(CTLineCreateWithAttributedString(string), ctx)
        let image = try #require(ctx.makeImage())
        let result = try await VisionTextRecognizer().recognize(image)
        for word in ["扫描测试", "ScanSew", "2026"] {
            #expect(result.plainText.contains(word))
        }
        let line = try #require(result.lines.first)
        #expect(line.confidence > 0)
        #expect(line.boundingBox.midY > 0.5)
        #expect(CGRect(x: 0, y: 0, width: 1, height: 1).contains(line.boundingBox))
    }

    @Test("导出 TXT 包含每页文字和页码")
    func exportText() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "scansew-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let pages = [
            ExportPage(image: Self.blankPage(), text: RecognizedText(lines: [.init(text: "第一页内容", boundingBox: .zero, confidence: 1)])),
            ExportPage(image: Self.blankPage(), text: nil),
        ]
        try PDFKitExporter().exportText(pages: pages, to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("第 1 页") && text.contains("第一页内容") && text.contains("第 2 页"))
    }

    @Test("PDF 逐页保留图片尺寸与中英文字层，关闭文字层后不可搜索")
    func pdfIsSearchable() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "scansew-export-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let searchableURL = folder.appending(path: "searchable.pdf")
        let imageOnlyURL = folder.appending(path: "image-only.pdf")
        let box = CGRect(x: 0.1, y: 0.65, width: 0.8, height: 0.12)
        let text = RecognizedText(lines: [.init(text: "扫描测试 ScanSew 2026", boundingBox: box, confidence: 1)])
        let pages = [
            ExportPage(image: Self.blankPage(width: 200, height: 280), text: text),
            ExportPage(image: Self.blankPage(width: 330, height: 150)),
        ]
        let exporter = PDFKitExporter()
        var loaded: [Int] = []
        try exporter.exportPDF(pageCount: pages.count, pageSize: .fitImage, includeTextLayer: true, to: searchableURL) {
            loaded.append($0)
            return pages[$0]
        }
        #expect(loaded == [0, 1])
        let pdf = try #require(PDFDocument(url: searchableURL))
        #expect(pdf.pageCount == 2)
        #expect(pdf.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 200, height: 280))
        #expect(pdf.page(at: 1)?.bounds(for: .mediaBox).size == CGSize(width: 330, height: 150))
        for word in ["扫描测试", "ScanSew", "2026"] {
            let match = try #require(pdf.findString(word).first)
            let page = try #require(match.pages.first)
            #expect(match.bounds(for: page).midY > 180)
        }

        try exporter.exportPDF(pages: pages, pageSize: .a4, includeTextLayer: false, to: imageOnlyURL)
        let imageOnly = try #require(PDFDocument(url: imageOnlyURL))
        #expect(imageOnly.findString("ScanSew").isEmpty)
        #expect(abs((imageOnly.page(at: 0)?.bounds(for: .mediaBox).height ?? 0) - 841.89) < 0.1)
    }
}
