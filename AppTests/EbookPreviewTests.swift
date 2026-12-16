import ScanSewAppCore
import LibraryKit
import PDFKit
import ScanKit
import Testing
import UIKit
@testable import ScanSew

@MainActor
struct EbookPreviewTests {
    @Test("文库按扫描页、电子书、文字排列，审片只显示前两项")
    func modeOrder() {
        #expect(DocumentReadingMode.libraryModes.map(\.rawValue) == ["扫描页", "电子书", "文字"])
        #expect(DocumentReadingMode.reviewModes.map(\.rawValue) == ["扫描页", "电子书"])
    }

    @Test("审片缓存跟随滤镜、裁边、修整、开本和页序，翻阅不使缓存失效")
    func draftCacheKey() {
        let model = makeReview()
        let initial = model.ebookKey
        model.currentIndex = 1
        #expect(model.ebookKey == initial)

        var previous = initial
        func expectEdit(_ edit: () -> Void) {
            edit()
            #expect(model.ebookKey != previous)
            previous = model.ebookKey
        }
        expectEdit { model.setFilter(.grayscale, forPageAt: 1) }
        expectEdit { model.setEdgeCleanup(false, forPageAt: 1) }
        expectEdit { model.setStraighten(false, forPageAt: 1) }
        expectEdit { model.setUnifiedBookLayout(true) }
        expectEdit {
            let quad = DocumentQuad(topLeft: CGPoint(x: 0.1, y: 1), topRight: CGPoint(x: 0.9, y: 1),
                                    bottomRight: CGPoint(x: 0.9, y: 0), bottomLeft: CGPoint(x: 0.1, y: 0))
            #expect(model.applyCrop(.init(quad: quad, gutter: nil), toPageWithID: model.pages[1].id))
        }
        expectEdit { model.moveCurrentPage(by: -1) }
        expectEdit { model.deletePage(at: 1) }
    }

    @Test("文库缓存跟随页序、滤镜和同路径下重写的裁边图")
    func libraryCacheKey() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(inMemory: true, rootDirectory: root)
        let image = try #require(makeImage().cgImage)
        let document = try await library.createDocument(pageImages: [image, image])
        let pages = document.orderedPages
        func key() -> EbookKey { .init(document: document, library: library) }
        let beforeEditing = key()
        pages[0].recognizedText = "后台 OCR 完成"
        #expect(key() == beforeEditing)
        pages[0].filterRawValue = "blackWhite"
        let filtered = key()
        #expect(filtered != beforeEditing)
        pages[0].order = 2
        let reordered = key()
        #expect(reordered != filtered)
        let url = library.url(forRelativePath: pages[0].originalImagePath)
        try Data([0x12]).write(to: url, options: .atomic)
        #expect(key() != reordered)
    }

    @Test("同一快照复用重排 PDF，修改滤镜后生成新的分享文件")
    func sharesCurrentEbook() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeReview()
        let preview = EbookPreviewModel<ScanReviewModel.EbookKey>()
        func start(_ key: ScanReviewModel.EbookKey) {
            preview.start(for: key, initialProgress: .preparing(completed: 0, total: 2)) { progress in
                try await model.makeEbook(enhancer: CoreImageEnhancer(), exporter: PDFKitExporter(),
                                          recognizer: ModeFixtureRecognizer(), temporaryDirectory: root,
                                          exportsDirectory: root, progress: progress)
            }
        }
        let key = model.ebookKey
        start(key)
        await preview.task?.value
        let url = try #require(preview.result(for: key)?.url)
        #expect(url.lastPathComponent.hasSuffix("-原版复刻.pdf"))
        let pdf = try #require(PDFDocument(url: url))
        #expect(pdf.pageCount == 2)
        #expect(pdf.findString("电子书测试文本", withOptions: []).count == 2)

        preview.stop()
        start(key)
        #expect(preview.task == nil)
        #expect(preview.result(for: key)?.url == url)

        // Changing the preview while the system share sheet owns the PDF must leave that file usable.
        var sharing = preview.result(for: key)
        model.setFilter(.grayscale, forPageAt: 0)
        let changed = model.ebookKey
        #expect(preview.result(for: changed) == nil)
        start(changed)
        await preview.task?.value
        #expect(preview.result(for: key) == nil)
        let updatedURL = try #require(preview.result(for: changed)?.url)
        #expect(updatedURL != url)
        #expect(sharing?.url == url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        sharing = nil
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("外观刷新 PDF，旧字号值不改变复刻行格局并保留分享文件")
    func typographyCache() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeReview()
        let preview = EbookPreviewModel<ScanReviewModel.EbookKey>()
        let key = model.ebookKey
        var analyses = 0

        func start(_ style: ReflowStyle) {
            preview.start(for: key, style: style, title: "排版验证",
                          initialProgress: .preparing(completed: 0, total: 2), exportsDirectory: root) { report in
                analyses += 1
                return try await model.prepareEbook(enhancer: CoreImageEnhancer(), recognizer: ModeFixtureRecognizer(),
                                                     temporaryDirectory: root, progress: report)
            }
        }

        var first: EbookArtifact?
        var urls = Set<URL>()
        for paper in ReflowStyle.Paper.allCases {
            var firstLineBounds: CGRect?
            for size in ReflowStyle.TextSize.allCases {
                let style = ReflowStyle(paper: paper, textSize: size)
                start(style)
                #expect(preview.result(for: key, style: style) == nil)
                await preview.task?.value
                let artifact = try #require(preview.result(for: key, style: style))
                #expect(urls.insert(artifact.url).inserted)
                let pdf = try #require(PDFDocument(url: artifact.url))
                let matches = pdf.findString("电子书测试文本", withOptions: [])
                #expect(matches.count == 2)
                let firstPage = try #require(pdf.page(at: 0))
                let match = try #require(matches.first)
                let bounds = match.bounds(for: firstPage)
                if let firstLineBounds { #expect(bounds == firstLineBounds) }
                else { firstLineBounds = bounds }
                #expect(pdf.pageCount == 2)
                let blue = try paperBlue(firstPage)
                #expect(paper == .warm ? (235...246).contains(blue) : blue >= 251)
                let pdfData = try Data(contentsOf: artifact.url)
                let hasBundledSerif = pdfData.range(of: Data("ScanSewNotoSerifSC-".utf8)) != nil
                let hasPingFang = pdfData.range(of: Data("PingFangSC-".utf8)) != nil
                #expect(hasBundledSerif == (paper != .modern))
                #expect(hasPingFang == (paper == .modern))
                #expect(!(pdf.string ?? "").contains("�"))
                for index in 0..<pdf.pageCount {
                    let page = try #require(pdf.page(at: index))
                    let selected = try #require(page.selection(for: page.bounds(for: .mediaBox)))
                    for line in selected.selectionsByLine() {
                        #expect(page.bounds(for: .mediaBox).insetBy(dx: 20, dy: 10).contains(line.bounds(for: page)))
                    }
                }
                if style == .standard { first = artifact }
                start(style)
                #expect(preview.task == nil)
            }
        }
        #expect(analyses == 1)
        #expect(urls.count == 9)
        let sharedURL = try #require(first?.url)
        #expect(preview.result(for: key, style: .standard) == nil)
        #expect(FileManager.default.fileExists(atPath: sharedURL.path))
        first = nil
        #expect(!FileManager.default.fileExists(atPath: sharedURL.path))
    }

    private func paperBlue(_ page: PDFPage) throws -> UInt8 {
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                                bitsPerComponent: 8, bytesPerRow: 4, space: colorSpace,
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.translateBy(x: -12, y: -12)
            page.draw(with: .mediaBox, to: context)
        }
        return rgba[2]
    }

    @Test("审片重排取消后，输入页、部分 PDF 与导出目录全部清理")
    func cancelledPreviewRemovesFiles() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeReview()
        let key = model.ebookKey
        let preview = EbookPreviewModel<ScanReviewModel.EbookKey>()
        preview.start(for: key, initialProgress: .preparing(completed: 0, total: 2)) { progress in
            try await model.makeEbook(enhancer: CoreImageEnhancer(), exporter: PDFKitExporter(),
                                      recognizer: ModeFixtureRecognizer(), temporaryDirectory: root,
                                      exportsDirectory: root) { event in
                await progress(event)
                if case .reflow(.reading(completed: 1, total: 2)) = event {
                    await MainActor.run { preview.cancel() }
                }
            }
        }
        let task = try #require(preview.task)
        await task.value
        #expect(preview.cancelled)
        #expect(preview.result(for: key) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test("从审片保存时复用重排识别的文字和坐标")
    func saveReusesOCR() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(inMemory: true, rootDirectory: root.appending(path: "library"))
        let ocr = ScanOCR(library: library, recognizer: VisionTextRecognizer(), includesEnglish: { true })
        let review = makeReview()
        let artifact = try await review.makeEbook(
            enhancer: CoreImageEnhancer(), exporter: PDFKitExporter(),
            recognizer: ModeFixtureRecognizer(), temporaryDirectory: root, exportsDirectory: root
        ) { _ in }
        let didSave = await review.save(to: library, enhancer: CoreImageEnhancer(), ocr: ocr, ebook: artifact)
        #expect(didSave)
        let document = try #require(try library.search("").first)
        #expect(!ocr.isWorking(on: document.id))
        for (page, expected) in zip(document.orderedPages, artifact.recognizedPages) {
            #expect(page.recognizedText == expected.plainText)
            let data = try #require(page.recognizedTextLayout)
            #expect(try JSONDecoder().decode(RecognizedText.self, from: data) == expected)
        }
    }

    private func makeReview() -> ScanReviewModel {
        let image = makeImage()
        return ScanReviewModel(pageCount: 2, defaultFilter: .original) { _ in image }
    }

    private func makeImage() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 350, height: 500)).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 350, height: 500))
        }
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

private struct ModeFixtureRecognizer: ReflowPageRecognizing {
    func recognize(_ image: CGImage) async throws -> [RecognizedText.Line] {
        (0..<10).map { index in
            .init(text: index == 2 ? "这是电子书测试文本，也应该出现在分享的 PDF 里。" : "松林深处传来流水声，沿岸石阶延伸到古寺门口。",
                  boundingBox: CGRect(x: 0.1, y: 0.85 - Double(index) * 0.05, width: 0.8, height: 0.03),
                  confidence: 1)
        }
    }
}
