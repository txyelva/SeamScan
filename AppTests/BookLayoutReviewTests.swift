import ScanSewAppCore
import LibraryKit
import PDFKit
import ScanKit
import SharedKit
import Testing
import UIKit
@testable import ScanSew

@MainActor
struct BookLayoutReviewTests {
    @Test("文档开本跟随自动摆正，显式切换优先，原图始终保留比例")
    func defaultAndExplicitOverride() throws {
        let image = PagePolishReviewTests.page(width: 500, height: 720, angle: 0)
        let model = ScanReviewModel(pageCount: 1, defaultFilter: .enhanced) { _ in image }
        #expect(model.usesUnifiedBookLayout(for: model.pages[0]))
        model.setStraighten(false, forPageAt: 0)
        #expect(!model.unifiesBookLayout)
        model.setUnifiedBookLayout(true)
        #expect(model.usesUnifiedBookLayout(for: model.pages[0]))
        model.setFilter(.original, forPageAt: 0)
        #expect(!model.usesUnifiedBookLayout(for: model.pages[0]))

        let spread = ScanReviewModel(pageCount: 1, defaultFilter: .enhanced) { _ in image }
        spread.setStraighten(false, forPageAt: 0)
        spread.splitCurrentPageManually(spread.pages[0], at: 0.5)
        #expect(spread.pages.count == 2)
        #expect(spread.unifiesBookLayout)
        spread.setUnifiedBookLayout(false)
        #expect(!spread.unifiesBookLayout)
    }

    @Test("同批保存使用同尺寸，关闭恢复原比例，裁边读取完整原图")
    func previewAndBatchSave() async throws {
        let images = [
            PagePolishReviewTests.page(width: 540, height: 720, angle: 0),
            PagePolishReviewTests.page(width: 610, height: 990, angle: 0),
        ]
        for unified in [true, false] {
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let library = try LibraryStore(inMemory: true, rootDirectory: root)
            let ocr = ScanOCR(library: library, recognizer: EmptyRecognizer())
            let model = ScanReviewModel(pageCount: images.count, defaultFilter: .enhanced) { images[$0] }
            for index in images.indices {
                model.setStraighten(false, forPageAt: index)
                model.setEdgeCleanup(false, forPageAt: index)
            }
            let quad = DocumentQuad(topLeft: .init(x: 0.1, y: 0.9), topRight: .init(x: 0.9, y: 0.9),
                                    bottomRight: .init(x: 0.9, y: 0.1), bottomLeft: .init(x: 0.1, y: 0.1))
            #expect(model.applyCrop(.init(quad: quad, gutter: nil), toPageWithID: model.pages[0].id))
            model.setUnifiedBookLayout(unified)
            let full = try #require(try await model.fullOriginal(for: model.pages[0]).cgImage)
            #expect(full.width == 540 && full.height == 720)
            let ratios = try await ratiosForPreview(model)
            #expect(await model.save(to: library, enhancer: IdentityEnhancer(), ocr: ocr))
            let document = try #require(try library.search("").first)
            let saved = try document.orderedPages.map {
                try ImageFile.load(library.url(forRelativePath: try #require($0.processedImagePath)))
            }
            let storedRatios = saved.map { Double($0.height) / Double($0.width) }
            for (previewRatio, savedRatio) in zip(ratios, storedRatios) {
                #expect(abs(previewRatio - savedRatio) < 0.004)
            }
            if unified {
                #expect(saved[0].width == saved[1].width && saved[0].height == saved[1].height)
                #expect(storedRatios.allSatisfy { abs($0 - 1.44) < 0.0001 })
            } else {
                #expect(abs(storedRatios[1] - 990.0 / 610) < 0.0001)
                #expect(abs(storedRatios[0] - storedRatios[1]) > 0.2)
            }
            try await wait(for: document, ocr: ocr)
        }
    }

    @Test("文库 OCR 和可搜索 PDF 共用最终开本坐标")
    func ocrAndPDFUseFinalCanvas() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(inMemory: true, rootDirectory: root)
        let ocr = ScanOCR(library: library, recognizer: PagePolishReviewTests.MarkerRecognizer())
        let original = PagePolishReviewTests.page(width: 1000, height: 1240, angle: 0, marker: CGPoint(x: 85, y: 550))
        let model = ScanReviewModel(pageCount: 1, defaultFilter: .enhanced) { _ in original }
        model.setEdgeCleanup(false, forPageAt: 0)
        model.setStraighten(false, forPageAt: 0)
        model.setUnifiedBookLayout(true)
        #expect(await model.save(to: library, enhancer: IdentityEnhancer(), ocr: ocr))
        let document = try #require(try library.search("").first)
        try await wait(for: document, ocr: ocr)
        let page = try #require(document.orderedPages.first)
        let recognized = try JSONDecoder().decode(RecognizedText.self, from: try #require(page.recognizedTextLayout))
        let box = try #require(recognized.lines.first?.boundingBox)
        #expect(CGRect(x: 0, y: 0, width: 1, height: 1).contains(box))
        let imageURL = library.url(forRelativePath: try #require(page.processedImagePath))
        let stored = try ImageFile.load(imageURL)
        let mark = try #require(PagePolishReviewTests.MarkerRecognizer.marker(in: stored))
        let expected = CGPoint(x: box.midX * Double(stored.width), y: (1 - box.midY) * Double(stored.height))
        #expect(hypot(expected.x - mark.midX, expected.y - mark.midY) <= 3)

        let url = root.appending(path: "layout.pdf")
        try PDFKitExporter().exportPDF(
            pages: [.init(image: stored, text: recognized)], pageSize: .fitImage,
            includeTextLayer: true, to: url
        )
        let pdf = try #require(PDFDocument(url: url))
        let selection = try #require(pdf.findString("标记", withOptions: []).first)
        let pdfPage = try #require(pdf.page(at: 0))
        let paper = pdfPage.bounds(for: .mediaBox)
        let bounds = selection.bounds(for: pdfPage)
        #expect(abs(bounds.midX / paper.width - box.midX) < 0.015)
        #expect(abs(bounds.midY / paper.height - box.midY) < 0.025)
    }

    private func ratiosForPreview(_ model: ScanReviewModel) async throws -> [Double] {
        var ratios: [Double] = []
        for page in model.pages {
            let preview = try await model.preview(for: page, using: IdentityEnhancer())
            let image = try #require(preview.image.cgImage)
            ratios.append(Double(image.height) / Double(image.width))
        }
        return ratios
    }

    private func wait(for document: ScanDocument, ocr: ScanOCR) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while ocr.isWorking(on: document.id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!ocr.isWorking(on: document.id))
    }

    nonisolated struct IdentityEnhancer: ImageEnhancing {
        func apply(_ filter: ScanFilter, to image: CGImage) throws -> CGImage { image }
    }

    nonisolated struct EmptyRecognizer: TextRecognizing {
        func recognize(_ image: CGImage, languages: [String]) async throws -> RecognizedText { .empty }
    }
}
