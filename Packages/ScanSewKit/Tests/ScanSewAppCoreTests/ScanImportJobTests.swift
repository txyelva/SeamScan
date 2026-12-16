import CoreGraphics
import Foundation
import ImageIO
import LibraryKit
import ScanKit
import ScanSewAppCore
import Testing

@MainActor
struct ScanImportJobTests {
    @Test func pdfPagesSurviveSourceRemovalAndAppendInOrder() async throws {
        let scratch = try StitchWorkspace()
        let source = scratch.url.appending(path: "scan.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 80, height: 100)
        let pdf = try #require(CGContext(source as CFURL, mediaBox: &bounds, nil))
        pdf.beginPDFPage(nil)
        pdf.endPDFPage()
        let next = CGRect(x: 0, y: 0, width: 120, height: 80)
        pdf.beginPDFPage([kCGPDFContextMediaBox as String: withUnsafeBytes(of: next) { Data($0) }] as CFDictionary)
        pdf.endPDFPage()
        pdf.closePDF()

        let model = ScanReviewModel(pageCount: 0, defaultFilter: .enhanced) { _ in nil }
        let job = try await ScanImportJob.prepare([source])
        job.append(to: model, filter: .enhanced)
        try FileManager.default.removeItem(at: source)
        #expect(model.pages.count == 2)
        let first = try await model.fullOriginalCGImage(for: model.pages[0])
        let second = try await model.fullOriginalCGImage(for: model.pages[1])
        #expect(first.width == 200 && first.height == 250)
        #expect(second.width == 300 && second.height == 200)
    }

    @Test func persistedReviewRecognitionSurvivesOpeningLibraryAgain() async throws {
        let scratch = try StitchWorkspace()
        let root = scratch.url.appending(path: "Application Support", directoryHint: .isDirectory)
        let url = try #require(Bundle.module.url(forResource: "input-0", withExtension: "png", subdirectory: "Fixtures"))
        let job = try await ScanImportJob.prepare([url])
        let model = ScanReviewModel(pageCount: 0, defaultFilter: .original) { _ in nil }
        job.append(to: model, filter: .original)

        let library = try LibraryStore(applicationSupportDirectory: root)
        let ocr = ScanOCR(library: library, recognizer: FixtureRecognizer())
        var savedID: UUID?
        let saved = await model.save(to: library, enhancer: CoreImageEnhancer(), ocr: ocr) { savedID = $0.id }
        try #require(saved)
        let id = try #require(savedID)
        let deadline = ContinuousClock.now + .seconds(5)
        while ocr.isWorking(on: id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let reopened = try LibraryStore(applicationSupportDirectory: root)
        let document = try #require(try reopened.document(withID: id))
        #expect(document.fullText == "本地识别")
        let page = try #require(document.orderedPages.first)
        #expect(FileManager.default.fileExists(atPath: reopened.url(forRelativePath: page.originalImagePath).path))
    }

    private struct FixtureRecognizer: TextRecognizing {
        func recognize(_ image: CGImage, languages: [String]) async throws -> RecognizedText {
            RecognizedText(lines: [.init(text: "本地识别", boundingBox: .init(x: 0.2, y: 0.6, width: 0.6, height: 0.1),
                                         confidence: 1)])
        }
    }

    @Test func reviewAppliesEXIFBeforeCrop() async throws {
        let url = try #require(Bundle.module.url(forResource: "input-0", withExtension: "png", subdirectory: "Fixtures"))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let raster = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let model = ScanReviewModel(pageCount: 1, defaultFilter: .original) { _ in
            ScanReviewImage(raster, orientation: .right)
        }
        let output = try await model.fullOriginalCGImage(for: model.pages[0], maxDimension: .infinity)
        #expect(output.width == raster.height)
        #expect(output.height == raster.width)
    }
}
