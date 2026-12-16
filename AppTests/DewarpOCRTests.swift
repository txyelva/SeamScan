import ScanSewAppCore
import LibraryKit
import PDFKit
import ScanKit
import SharedKit
import Testing
import UIKit
@testable import ScanSew

/// 显示压平开关共用一份展平文字识别图，位置跟随显示图。
@MainActor
struct DewarpOCRTests {
    @Test("压平开 / 关：同一张跨页、同样拆页和滤镜，文字层和 PDF 文字逐字相同；压平后的框按模型换算，识别用图用完即删")
    func flatteningKeepsRecognizedTextIdentical() async throws {
        let on = try await saveSpread(flattening: true)
        let off = try await saveSpread(flattening: false)
        defer { for run in [on, off] { try? FileManager.default.removeItem(at: run.root) } }
        try #require(on.pages.count == 2 && off.pages.count == 2)

        for (a, b) in zip(on.pages, off.pages) {
            #expect(a.recognizedText != nil && a.recognizedText == b.recognizedText, "文字 \(a.recognizedText ?? "nil") ≠ \(b.recognizedText ?? "nil")")
            // 两页都真的压平了：显示的图和不压平时不同，文字框按模型换算过
            let flattened = try Data(contentsOf: on.library.url(forRelativePath: try #require(a.processedImagePath)))
            let plain = try Data(contentsOf: off.library.url(forRelativePath: try #require(b.processedImagePath)))
            #expect(flattened != plain, "压平开时这一页应当被压平")
            let mapped = try JSONDecoder().decode(RecognizedText.self, from: try #require(a.recognizedTextLayout))
            let source = try JSONDecoder().decode(RecognizedText.self, from: try #require(b.recognizedTextLayout))
            #expect(mapped.lines.map(\.text) == source.lines.map(\.text))
            #expect(mapped.lines.map(\.boundingBox) != source.lines.map(\.boundingBox), "压平页的文字框应当换算到压平后的图上")
            #expect(on.library.recognitionSource(documentID: on.documentID, pageID: a.id) == nil, "识别完应当删掉识别用图")
        }

        let pdfOn = try exportPDF(on), pdfOff = try exportPDF(off)
        #expect(pdfOn.pageCount == 2 && pdfOff.pageCount == 2)
        for index in 0..<2 {
            let textOn = pdfOn.page(at: index)?.string ?? "", textOff = pdfOff.page(at: index)?.string ?? ""
            #expect(!textOn.isEmpty && textOn == textOff, "PDF 第 \(index + 1) 页文字层 \(textOn) ≠ \(textOff)")
        }
    }

    @Test("拿不准弯曲（本来就平的书页）不压平：没有识别用图，文字框原样（恒等映射）")
    func unflattenedBookPageKeepsBoxes() async throws {
        let flat = try await saveSpread(flattening: true, image: Self.spread(curl: 0), unifiesBookLayout: false)
        defer { try? FileManager.default.removeItem(at: flat.root) }
        for page in flat.pages {
            let layout = try JSONDecoder().decode(RecognizedText.self, from: try #require(page.recognizedTextLayout))
            #expect(layout.lines.map(\.boundingBox) == FingerprintRecognizer.boxes, "不压平时文字框应当原样")
        }
    }

    @Test("黑白只影响显示图片，OCR 使用与彩色扫描件相同的展平底稿")
    func blackWhiteUsesColorOCR() async throws {
        let image = Self.spread(curl: 0.03)
        let color = try await saveSpread(flattening: true, image: image)
        let binary = try await saveSpread(flattening: true, image: image, filter: .blackWhite)
        defer { for run in [color, binary] { try? FileManager.default.removeItem(at: run.root) } }
        try #require(color.pages.count == 2 && binary.pages.count == 2)
        for (a, b) in zip(color.pages, binary.pages) {
            #expect(a.recognizedText != nil && a.recognizedText == b.recognizedText)
            let aText = try JSONDecoder().decode(RecognizedText.self, from: try #require(a.recognizedTextLayout))
            let bText = try JSONDecoder().decode(RecognizedText.self, from: try #require(b.recognizedTextLayout))
            #expect(aText.lines.map(\.text) == bText.lines.map(\.text))
            let colorURL = color.library.url(forRelativePath: try #require(a.processedImagePath))
            let binaryURL = binary.library.url(forRelativePath: try #require(b.processedImagePath))
            #expect(try Data(contentsOf: colorURL) != Data(contentsOf: binaryURL))
        }
    }

    // MARK: - 辅助

    private struct SavedRun {
        let root: URL
        let library: LibraryStore
        let documentID: UUID
        let pages: [ScanPage]
    }

    private func saveSpread(
        flattening: Bool,
        image: UIImage = DewarpOCRTests.spread(curl: 0.03),
        unifiesBookLayout: Bool? = nil,
        filter: ScanFilter = .enhanced
    ) async throws -> SavedRun {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let library = try LibraryStore(inMemory: true, rootDirectory: root)
        let ocr = ScanOCR(library: library, recognizer: FingerprintRecognizer())
        let model = ScanReviewModel(pageCount: 1, defaultFilter: filter) { _ in image }
        model.flattensBookPages = flattening
        model.splitCurrentPageManually(model.pages[0], at: 0.5)
        if let unifiesBookLayout {
            model.setUnifiedBookLayout(unifiesBookLayout)
        }
        try #require(model.pages.count == 2)
        let saved = await model.save(to: library, enhancer: CoreImageEnhancer(), ocr: ocr)
        try #require(saved, "\(model.errorMessage ?? "")")
        let document = try #require(try library.search("").first)
        let deadline = ContinuousClock.now + .seconds(20)
        while ocr.isWorking(on: document.id) || document.pages.contains(where: { $0.recognizedText == nil }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return SavedRun(root: root, library: library, documentID: document.id, pages: document.orderedPages)
    }

    private func exportPDF(_ run: SavedRun) throws -> PDFDocument {
        let url = run.root.appending(path: "export.pdf")
        let pages = run.pages.map { page in
            ScanExportPage(imageURL: run.library.url(forRelativePath: page.processedImagePath ?? page.originalImagePath),
                           text: page.recognizedText, layout: page.recognizedTextLayout)
        }
        try PDFKitExporter().exportPDF(pageCount: pages.count, pageSize: .fitImage, includeTextLayer: true, to: url) { index in
            ExportPage(image: try ImageFile.load(pages[index].imageURL), text: pages[index].recognizedText)
        }
        return try #require(PDFDocument(url: url))
    }

    /// 两页中文跨页（2000×1300，中缝在正中），每页靠中缝一侧按 d = curl·页高·pos² 纵向下沉（与样张生成方式相同）
    nonisolated static func spread(curl: Double) -> UIImage {
        let w = 2000, h = 1300
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let sentences = ["夜里起了风，灯光照过纸张，字迹清楚，河面只有船桨声。", "这一行靠近书脊，句号和括号仍然完整，远处的钟敲了三次。",
                         "既要辨出阴影中的字，也要保留行距，先读左页再读右页。", "扫描样页请核对页码及页序，正文从页眉下开始一直到页脚。"]
        let flat = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { context in
            UIColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 30),
                                                             .foregroundColor: UIColor(white: 0.1, alpha: 1)]
            for row in 0..<23 {
                for x in [90, 1090] {
                    (sentences[(row + x / 1000) % sentences.count] as NSString)
                        .draw(at: CGPoint(x: x, y: 120 + row * 46), withAttributes: attributes)
                }
            }
        }
        guard curl > 0, let source = flat.cgImage else { return flat }
        let input = RGBA(source)
        var output = [UInt8](repeating: 0, count: w * h * 4)
        for x in 0..<w {
            let pos = x < w / 2 ? Double(x) / Double(w / 2) : 1 - Double(x - w / 2) / Double(w / 2)
            let d = curl * Double(h) * pos * pos
            for y in 0..<h {
                let sy = Double(y) - d, y0 = Int(sy.rounded(.down)), t = sy - Double(y0)
                let a = max(0, min(h - 1, y0)), b = max(0, min(h - 1, y0 + 1))
                for c in 0..<4 {
                    let v = Double(input.bytes[(a * w + x) * 4 + c]) * (1 - t) + Double(input.bytes[(b * w + x) * 4 + c]) * t
                    output[(y * w + x) * 4 + c] = UInt8(v.rounded())
                }
            }
        }
        return UIImage(cgImage: RGBA(bytes: output, width: w, height: h).image)
    }

    private nonisolated struct RGBA {
        var bytes: [UInt8]
        let width: Int, height: Int

        init(bytes: [UInt8], width: Int, height: Int) { self.bytes = bytes; self.width = width; self.height = height }

        init(_ image: CGImage) {
            width = image.width
            height = image.height
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            self.bytes = bytes
        }

        var image: CGImage {
            let data = CFDataCreate(nil, bytes, bytes.count)!
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                           provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }
    }

    /// 识别结果 = 图片像素的指纹：两次识别的文字相同，说明识别的是同一张图
    private nonisolated struct FingerprintRecognizer: TextRecognizing {
        static let boxes = [CGRect(x: 0.1, y: 0.8, width: 0.7, height: 0.03), CGRect(x: 0.1, y: 0.3, width: 0.7, height: 0.03)]

        func recognize(_ image: CGImage, languages: [String]) async throws -> RecognizedText {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in RGBA(image).bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
            return RecognizedText(lines: [
                .init(text: "页面指纹 \(String(hash, radix: 16))", boundingBox: Self.boxes[0], confidence: 1),
                .init(text: "第二行 \(image.width)×\(image.height)", boundingBox: Self.boxes[1], confidence: 1),
            ])
        }
    }
}
