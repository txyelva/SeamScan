import ScanSewAppCore
import LibraryKit
import PDFKit
import ScanKit
import Testing
import UIKit
@testable import ScanSew

@MainActor
struct ReflowExportTests {
    @Test("TXT 可导出 AI 校对版本，同时保留本地 OCR 原文")
    func selectedTextEdition() async throws {
        let fixture = try await makeDocument()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let pages = ScanExport.pages(for: fixture.document, in: fixture.library)
        let local = try await ScanExport.makeFiles(
            title: fixture.document.title, pages: pages, format: .text, exporter: PDFKitExporter(),
            exportsDirectory: fixture.exports
        )
        let ai = try await ScanExport.makeFiles(
            title: fixture.document.title, pages: pages, format: .text, exporter: PDFKitExporter(),
            exportsDirectory: fixture.exports, textOverride: ["AI 校对正文", nil]
        )
        let localText = try String(contentsOf: #require(local.urls.first), encoding: .utf8)
        let aiText = try String(contentsOf: #require(ai.urls.first), encoding: .utf8)
        #expect(localText.contains("原版识别记录"))
        #expect(!localText.contains("AI 校对正文"))
        #expect(aiText.contains("AI 校对正文"))
        #expect(!aiText.contains("原版识别记录"))
        try assertUnchanged(fixture)
    }

    @Test("重排是文库独立导出，按页序读取并保留原图、处理图和识别记录")
    func reflowDoesNotChangeLibrary() async throws {
        let fixture = try await makeDocument()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let recognizer = FixtureRecognizer()
        let progress = ProgressLog()
        let files = try await ScanExport.makeFiles(
            title: fixture.document.title, pages: ScanExport.pages(for: fixture.document, in: fixture.library),
            format: .reflowPDF, exporter: PDFKitExporter(), reflow: ReflowPipeline(recognizer: recognizer),
            exportsDirectory: fixture.exports
        ) { await progress.append($0) }
        let url = try #require(files.urls.first)
        #expect(files.urls.count == 1)
        #expect(url.lastPathComponent == "书页-重排电子书.pdf")
        let pdf = try #require(PDFDocument(url: url))
        #expect(pdf.pageCount == 2)
        #expect(pdf.page(at: 0)?.string?.contains("第160号") == true)
        #expect(pdf.page(at: 1)?.string?.contains("第240号") == true)
        #expect(pdf.findString("县宗", withOptions: []).count == 2)
        let events = await progress.values
        #expect(events == [.reading(completed: 0, total: 2), .reading(completed: 1, total: 2),
                           .reading(completed: 2, total: 2), .writingPDF])

        let scanPDF = try await ScanExport.makeFiles(
            title: fixture.document.title, pages: ScanExport.pages(for: fixture.document, in: fixture.library),
            format: .pdf, exporter: PDFKitExporter(), exportsDirectory: fixture.exports
        )
        let scanURL = try #require(scanPDF.urls.first)
        let originalPDF = try #require(PDFDocument(url: scanURL))
        #expect(originalPDF.pageCount == 2)
        #expect(originalPDF.findString("原版识别记录", withOptions: []).count == 1)
        #expect(originalPDF.findString("县宗", withOptions: []).isEmpty)
        try assertUnchanged(fixture)
    }

    @Test("识别完成一页后取消，清理临时导出目录并保留文库页")
    func cancellationRemovesPartialExport() async throws {
        let fixture = try await makeDocument()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let pages = ScanExport.pages(for: fixture.document, in: fixture.library)
        let title = fixture.document.title
        let exports = fixture.exports
        let progress = ProgressLog()
        let task = Task {
            try await ScanExport.makeFiles(title: title, pages: pages, format: .reflowPDF,
                                           exporter: PDFKitExporter(), reflow: ReflowPipeline(recognizer: FixtureRecognizer()),
                                           exportsDirectory: exports) { value in
                await progress.append(value)
                if value == .reading(completed: 1, total: 2) { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let events = await progress.values
        #expect(events == [.reading(completed: 0, total: 2), .reading(completed: 1, total: 2)])
        #expect(try FileManager.default.contentsOfDirectory(atPath: exports.path).isEmpty)
        try assertUnchanged(fixture)
    }

    @Test("文库导出支持注入校对器，修正只出现在矢量副本中")
    func injectedProofreaderChangesOnlyExportedPDF() async throws {
        let fixture = try await makeDocument()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let files = try await ScanExport.makeFiles(
            title: fixture.document.title, pages: ScanExport.pages(for: fixture.document, in: fixture.library),
            format: .reflowPDF, exporter: PDFKitExporter(), reflow: ReflowPipeline(recognizer: FixtureRecognizer()),
            exportsDirectory: fixture.exports
        )
        let corrected = try await ScanExport.makeFiles(
            title: fixture.document.title, pages: ScanExport.pages(for: fixture.document, in: fixture.library),
            format: .reflowPDF, exporter: PDFKitExporter(),
            reflow: ReflowPipeline(recognizer: FixtureRecognizer(), proofreader: FixtureProofreader()),
            exportsDirectory: fixture.exports
        )
        let uncorrectedURL = try #require(files.urls.first)
        let correctedURL = try #require(corrected.urls.first)
        #expect(uncorrectedURL != correctedURL)
        let baseline = try #require(PDFDocument(url: uncorrectedURL))
        #expect(baseline.findString("县宗", withOptions: []).count == 2)
        let pdf = try #require(PDFDocument(url: correctedURL))
        #expect(pdf.findString("昙宗", withOptions: []).count == 2)
        #expect(pdf.findString("县宗", withOptions: []).isEmpty)
        try assertUnchanged(fixture)
    }

    private struct Fixture {
        let root: URL
        let exports: URL
        let library: LibraryStore
        let document: ScanDocument
        let pageIDs: [UUID]
        let recognizedText: [String?]
        let recognizedLayouts: [Data?]
        let files: [URL: Data]
    }

    private func makeDocument() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            let library = try LibraryStore(inMemory: true, rootDirectory: root.appending(path: "library"))
            let processed = try Self.image(width: 160)
            let document = try await library.createDocument(title: "书页", pageCount: 2, processPage: { index, _ in
                index == 0 ? processed : nil
            }) { index in
                try Self.image(width: 200 + 40 * index)
            }
            let pages = document.orderedPages
            let recognized = RecognizedText(lines: [.init(text: "原版识别记录",
                                                        boundingBox: CGRect(x: 0.1, y: 0.7, width: 0.8, height: 0.06),
                                                        confidence: 1)])
            try library.saveRecognition(text: recognized.plainText, layout: JSONEncoder().encode(recognized), for: pages[0])
            let paths = pages.flatMap { [$0.originalImagePath, $0.processedImagePath].compactMap { $0 } }
            let originals = try Dictionary(uniqueKeysWithValues: paths.map {
                let url = library.url(forRelativePath: $0)
                return (url, try Data(contentsOf: url))
            })
            return Fixture(root: root, exports: root.appending(path: "exports"),
                           library: library, document: document, pageIDs: pages.map(\.id),
                           recognizedText: pages.map(\.recognizedText), recognizedLayouts: pages.map(\.recognizedTextLayout),
                           files: originals)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private func assertUnchanged(_ fixture: Fixture) throws {
        let docs = try fixture.library.search("")
        #expect(docs.map(\.id) == [fixture.document.id])
        let pages = try #require(docs.first).orderedPages
        #expect(pages.map(\.id) == fixture.pageIDs)
        #expect(pages.map(\.recognizedText) == fixture.recognizedText)
        #expect(pages.map(\.recognizedTextLayout) == fixture.recognizedLayouts)
        let actualURLs = pages.flatMap { [$0.originalImagePath, $0.processedImagePath].compactMap { $0 } }
            .map { fixture.library.url(forRelativePath: $0) }
        #expect(Set(actualURLs) == Set(fixture.files.keys))
        for (url, original) in fixture.files { #expect(try Data(contentsOf: url) == original) }
    }

    private static func image(width: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: 320, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 320))
        return try #require(context.makeImage())
    }
}

private actor ProgressLog {
    var values: [ReflowProgress] = []
    func append(_ progress: ReflowProgress) { values.append(progress) }
}

private struct FixtureRecognizer: ReflowPageRecognizing {
    func recognize(_ image: CGImage) async throws -> [RecognizedText.Line] {
        (0..<10).map { index in
            .init(text: index == 0 ? "其中只县宗一僧受封，第\(image.width)号书页。" : "松林深处传来流水声，沿岸石阶延伸到古寺门口。",
                  boundingBox: CGRect(x: 0.1, y: 0.85 - Double(index) * 0.05, width: 0.8, height: 0.03),
                  confidence: 1)
        }
    }
}

private struct FixtureProofreader: ReflowProofreading {
    func proofread(_ text: ReflowText) async throws -> ReflowText {
        var corrected = text
        corrected.paragraphs = text.paragraphs.map { $0.replacingOccurrences(of: "县宗", with: "昙宗") }
        return corrected
    }
}
