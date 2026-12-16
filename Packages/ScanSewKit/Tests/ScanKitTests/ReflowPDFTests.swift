import CoreGraphics
import Foundation
import PDFKit
import SharedKit
import Testing
@testable import ScanKit

struct ReflowPDFTests {
    @Test func joinsWrappedLinesAndRetainsPageFurniture() {
        let layout = ReflowLayout.analyze(lines: Self.rows)
        #expect(layout.kind == .text)
        #expect(layout.header == "倚天屠龙记")
        #expect(layout.title == "第一回 天涯思君不可忘")
        #expect(layout.pageNumber == "· 6 ·")
        #expect(layout.paragraphs.map(\.sourceLineCount) == [4, 4])
        #expect(layout.paragraphs.map(\.indented) == [true, true])
        #expect(layout.paragraphs[0].text.contains("作响。炉火尚温。"))
        #expect(layout.paragraphs[1].text.hasPrefix("次日清晨"))
    }

    @Test func recognizesOpeningRolesAndKeepsBodyParagraphs() throws {
        let opening = [
            Self.line("推荐序一", 0.45, 0.92, 0.10, height: 0.017),
            Self.line("企业创新的条件", 0.35, 0.86, 0.30, height: 0.024),
            Self.line("创始人兼 CEO 陆奇", 0.32, 0.82, 0.36, height: 0.021),
        ]
        let layout = ReflowLayout.analyze(lines: opening + Array(Self.rows.dropFirst(2)))
        #expect(Array(layout.blocks.prefix(3)) == [
            .h2("推荐序一"), .h1("企业创新的条件"), .byline("创始人兼 CEO 陆奇")
        ])
        #expect(layout.header == nil)
        #expect(layout.paragraphs.map(\.sourceLineCount) == [1, 1, 4, 4])
        var corrected = layout.editableText
        corrected.paragraphs[1] = "研究员 李明"
        #expect(try layout.replacingText(with: corrected).blocks[2] == .byline("研究员 李明"))
    }

    @Test func distinguishesSubheadingQuoteAndListFromShortBodyLines() {
        let wide = (0..<5).map { Self.line("接续正文的普通句子，书页内容仍需要保持原有顺序。", 0.10,
                                          0.90 - Double($0) * 0.04, 0.80) }
        let lower = [
            Self.line("如何观察", 0.41, 0.68, 0.18, height: 0.026),
            Self.line(" “引文独立于正文，用于呈现作者观察的记录", 0.165, 0.62, 0.67),
            Self.line(" 其中第二行沿用同一缩进，也应属于这段引文。”", 0.165, 0.58, 0.67),
            Self.line("一、列出的第一项内容需要连同换行完整保留", 0.10, 0.53, 0.80),
            Self.line("这里接着说明第一项的条件。", 0.16, 0.49, 0.45),
            Self.line("• 第二项从独立标记开始", 0.10, 0.45, 0.40),
            Self.line("普通句子的末尾。", 0.10, 0.41, 0.30)
        ]
        let layout = ReflowLayout.analyze(lines: wide + lower)
        #expect(layout.blocks.contains(.h3("如何观察")))
        #expect(layout.blocks.contains(.quote("“引文独立于正文，用于呈现作者观察的记录其中第二行沿用同一缩进，也应属于这段引文。”")))
        #expect(layout.blocks.contains(.listItem("一、列出的第一项内容需要连同换行完整保留这里接着说明第一项的条件。")))
        #expect(layout.blocks.contains(.paragraph(text: "普通句子的末尾。", indented: false)))
        #expect(ReflowLayout.listMarker(in: "1.5倍的增长") == nil)
    }

    @Test func routesSparseAndMulticolumnPagesToImages() {
        #expect(ReflowLayout.analyze(lines: []).kind == .image)
        let columns = (0..<10).flatMap { i in
            [0.08, 0.54].map { x in
                Self.line("本栏文字次序须完整保留", x, 0.85 - Double(i) * 0.045, 0.38)
            }
        }
        #expect(ReflowLayout.analyze(lines: columns).kind == .image)
    }

    @Test func cropsPhotoAndWritesSelectableChinese() throws {
        let image = try Self.image(photo: true)
        let lines = Array(Self.rows.dropFirst(2)).offset(dy: -0.12)
        let layout = ReflowLayout.analyze(lines: lines, image: image)
        #expect(layout.kind == .illustratedText)
        #expect(layout.photo?.contains(CGPoint(x: 0.38, y: 0.80)) == true)
        let body = ReflowLayout.analyze(lines: Self.rows)
        let layouts = [body, layout, .imagePage(reason: "插画")]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let ranges = try ReflowPDFExporter.write(to: url, pageCount: layouts.count) {
            .init(image: image, layout: layouts[$0])
        }
        #expect(ranges == [1...1, 2...2, 3...3])
        let pdf = try #require(PDFDocument(url: url))
        #expect(pdf.pageCount == 3)
        #expect(pdf.findString("天涯思君不可忘", withOptions: []).count == 1)
        #expect(pdf.findString("炉火尚温", withOptions: []).count == 2)
        let raw = try #require(CGPDFDocument(url as CFURL))
        #expect(Self.imageCount(in: raw.page(at: 1)) == 0)
        #expect(Self.imageCount(in: raw.page(at: 2)) == 1)
        #expect(Self.imageCount(in: raw.page(at: 3)) == 1)
        #expect(pdf.page(at: 2)?.string?.isEmpty != false)
    }

    @Test func laysOutLongTextAcrossMultipleSheets() throws {
        let long = String(repeating: "风吹过竹林，月照山径。", count: 180)
        let rows = (0..<9).map { Self.line(long, 0.1, 0.90 - Double($0) * 0.05, 0.8) }
        let layout = ReflowLayout.analyze(lines: rows)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try Self.image(photo: false)
        let ranges = try ReflowPDFExporter.write(to: url, pageCount: 1) { _ in .init(image: image, layout: layout) }
        let pdf = try #require(PDFDocument(url: url))
        #expect(pdf.pageCount > 1)
        #expect(ranges == [1...pdf.pageCount])
        let extracted = (pdf.string ?? "").filter { !$0.isWhitespace }
        #expect(extracted.filter { $0 == "竹" }.count == 9 * 180)
    }

    @Test func injectedRecognitionAndProofreadingReachAllOutputs() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source.png")
        try ImageFile.write(Self.image(photo: false), to: source, format: .png)
        let original = try Data(contentsOf: source)
        var lines = Self.rows
        lines[2].text = "其中只县宗一僧受封为大将军，其余十二僧不愿为官。"
        let recognizer = FixedRecognizer(lines: lines)
        let url = root.appending(path: "book.pdf")
        let baseline = try await ReflowPipeline(recognizer: recognizer).export(sources: [source], to: url)
        #expect(baseline.plainText.contains("县宗"))
        #expect(baseline.markdown.contains("县宗"))

        let corrected = try await ReflowPipeline(recognizer: recognizer, proofreader: CorrectName())
            .export(sources: [source], to: url)
        #expect(corrected.plainText == baseline.plainText.replacingOccurrences(of: "县宗", with: "昙宗"))
        #expect(corrected.markdown == baseline.markdown.replacingOccurrences(of: "县宗", with: "昙宗"))
        #expect(corrected.layouts[0].paragraphs.map(\.sourceLineCount) == baseline.layouts[0].paragraphs.map(\.sourceLineCount))
        #expect(corrected.pdfPageRanges == baseline.pdfPageRanges)
        let pdf = try #require(PDFDocument(url: url))
        #expect(pdf.findString("昙宗", withOptions: []).count == 1)
        #expect(pdf.findString("县宗", withOptions: []).isEmpty)
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func reusesOnlyCanonicalSavedRecognition() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source.png")
        try ImageFile.write(Self.image(photo: false), to: source, format: .png)
        let destination = root.appending(path: "book.pdf")
        let pipeline = ReflowPipeline(recognizer: FixedRecognizer(lines: []))
        let canonical = RecognizedText(lines: Self.rows, isCanonicalBookOCR: true)
        let reused = try await pipeline.export(sources: [source], savedRecognition: { _ in canonical }, to: destination)
        #expect(reused.layouts.first?.kind == .text)
        #expect(reused.layouts.first?.header == "倚天屠龙记")
        let legacy = RecognizedText(lines: Self.rows)
        let fresh = try await pipeline.export(sources: [source], savedRecognition: { _ in legacy }, to: destination)
        #expect(fresh.layouts.first?.kind == .image)
    }

    @Test func cancellationPreservesExistingDestination() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source.png")
        try ImageFile.write(Self.image(photo: false), to: source, format: .png)
        let existing = Data("existing".utf8)
        let url = root.appending(path: "book.pdf")
        try existing.write(to: url)
        let task = Task {
            try await ReflowPipeline(recognizer: FixedRecognizer(lines: Self.rows)).export(sources: [source], to: url) {
                if $0 == .writingPDF { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let image = try Self.image(photo: false)
        let layout = ReflowLayout.analyze(lines: Self.rows)
        let renderTask = Task {
            try ReflowPDFExporter.write(to: url, pageCount: 2) { index in
                if index == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                return .init(image: image, layout: layout)
            }
        }
        await #expect(throws: CancellationError.self) { try await renderTask.value }
        #expect(try Data(contentsOf: url) == existing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["book.pdf", "source.png"])
    }

    private struct FixedRecognizer: ReflowPageRecognizing {
        let lines: [RecognizedText.Line]
        func recognize(_ image: CGImage) async throws -> [RecognizedText.Line] { lines }
    }

    private struct CorrectName: ReflowProofreading {
        func proofread(_ text: ReflowText) async throws -> ReflowText {
            var output = text
            output.paragraphs = text.paragraphs.map { $0.replacingOccurrences(of: "县宗", with: "昙宗") }
            return output
        }
    }

    static func imageCount(in page: CGPDFPage?) -> Int {
        guard let dictionary = page?.dictionary else { return -1 }
        var resources: CGPDFDictionaryRef?
        var objects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return 0 }
        var count = 0
        CGPDFDictionaryApplyFunction(objects, { _, object, info in
            var stream: CGPDFStreamRef?
            var name: UnsafePointer<CChar>?
            guard let info, CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetName(dictionary, "Subtype", &name), let name,
                  String(cString: name) == "Image" else { return }
            info.assumingMemoryBound(to: Int.self).pointee += 1
        }, &count)
        return count
    }

    private static func image(photo: Bool) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 400, height: 600, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 600))
        if photo {
            context.setFillColor(red: 0.53, green: 0.15, blue: 0.08, alpha: 1)
            context.fill(CGRect(x: 95, y: 440, width: 120, height: 100))
        }
        return try #require(context.makeImage())
    }

    private static func line(_ text: String, _ x: Double, _ y: Double, _ width: Double,
                             height: Double = 0.022) -> RecognizedText.Line {
        .init(text: text, boundingBox: CGRect(x: x, y: y, width: width, height: height), confidence: 1)
    }

    private static let rows: [RecognizedText.Line] = [
        line("倚天屠龙记", 0.42, 0.94, 0.16, height: 0.017),
        line("第一回 天涯思君不可忘", 0.31, 0.85, 0.38, height: 0.036),
        line("夜深之后，山风吹过松林，院内石阶落满了青翠的松针。", 0.16, 0.76, 0.74),
        line("众人沿着小径穿过竹林，回首望见远处山谷泛起淡淡的雾。", 0.10, 0.72, 0.80),
        line("屋外风声渐歇，残月照在溪边，山间只余流水淙淙作响。", 0.10, 0.68, 0.80),
        line("炉火尚温。", 0.10, 0.64, 0.17),
        line("次日清晨，村中少年早早起身，挑水走过山腰的石桥。", 0.16, 0.60, 0.74),
        line("他望见对岸有人牵马而来，立刻放下水桶，迎上前去。", 0.10, 0.56, 0.80),
        line("两人谈起昨夜的风雨，转眼山雾便散尽，满山皆是晴光。", 0.10, 0.52, 0.80),
        line("一路笑语。", 0.10, 0.48, 0.17),
        line("· 6 ·", 0.45, 0.04, 0.10, height: 0.014),
    ]
}

private extension Array where Element == RecognizedText.Line {
    func offset(dy: CGFloat) -> Self {
        map { .init(text: $0.text, boundingBox: $0.boundingBox.offsetBy(dx: 0, dy: dy), confidence: $0.confidence) }
    }
}
