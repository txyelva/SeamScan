import Foundation
import ImageIO
import LibraryKit
import PDFKit
import ScanKit
import ScanSewAppCore
import Testing
import UniformTypeIdentifiers
@testable import ScanSewMac

@MainActor
@Suite(.serialized)
struct LibraryWorkbenchTests {
    @Test
    func offlineTextSearchAndBatchExports() async throws {
        let root = try StitchWorkspace()
        let library = try LibraryStore(inMemory: true, rootDirectory: root.url)
        try await MacM3Fixture.seed(library)
        let search = try library.search("城市的屋檐")
        #expect(search.map(\.title) == ["纸页与城市"])
        #expect(try library.search("海港").count == 1)
        #expect(try library.search("没有匹配").isEmpty)
        let jobs = try library.search("").prefix(2).map {
            MacLibraryExport.Job(title: $0.title, pages: ScanExport.pages(for: $0, in: library),
                originals: $0.orderedPages.map { library.url(forRelativePath: $0.originalImagePath) })
        }
        for format in [ScanExportFormat.pdf, .replicaPDF, .text, .images] {
            let output = try await MacLibraryExport.write(jobs, format: format, to: root.url)
            let folders = try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
            #expect(folders.count == jobs.count)
            for folder in folders {
                let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                let file = try #require(files.first)
                switch format {
                case .images:
                    let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
                    #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
                case .text:
                    #expect(!(try String(contentsOf: file, encoding: .utf8)).isEmpty)
                case .pdf, .replicaPDF:
                    #expect(PDFDocument(url: file)?.pageCount == 1)
                case .reflowPDF:
                    Issue.record("Unexpected reflow export")
                }
            }
        }
    }

    @Test
    func modelsAreVisibleAndMockNeverRequiresAStoredCredential() async throws {
        let store = MacM3Fixture.makeStore()
        let provider = try #require(store.selectableProviders.first)
        let ids = try await store.client.models(provider: provider, key: store.key(for: provider.id))
        _ = try await store.client.test(provider: provider, model: "mock-vision", key: store.key(for: provider.id))
        let rejected = VisionModel(id: "mock-vision", supportsVision: false)
        let models = MacAISettingsModel.models(ids + [" mock-vision ", ""], existing: [rejected])
        #expect(models == [rejected, VisionModel(id: "mock-vision-alternate")])
        #expect(MacAISettingsModel.message(AIKeychainError.missingEntitlement).contains("Mac Development 描述文件"))
    }

    @Test(.timeLimit(.minutes(1)))
    func proofreadKeepsPagesAlignedAndUpdatesVectorText() async throws {
        let root = try StitchWorkspace()
        let library = try LibraryStore(inMemory: true, rootDirectory: root.url)
        try await MacM3Fixture.seed(library)
        let document = try #require(library.search("纸页与城市").first)
        let sources = ScanExport.pages(for: document, in: library)
        let identity = EbookKey(document: document, library: library)
        let store = MacM3Fixture.makeStore()
        let provider = try #require(store.selectableProviders.first)
        let model = try #require(provider.models.first)
        let restoration = AIRestoration(exportsDirectory: root.url)
        defer { restoration.reset() }
        var errors: [String] = []
        restoration.start(.init(provider: provider, model: model, indices: [0, 1]),
                          identity: identity, sources: sources, store: store, style: .standard) {
            errors.append($0)
        }
        try await waitForPDF(restoration)
        let first = try #require(restoration.artifact)
        let count = sources.count
        let second = ProofreadPagination.turn(0, by: 1, count: count)
        let index = ProofreadPagination.pdfPage(for: second, ranges: first.pageRanges)
        #expect(ProofreadPagination.sourcePage(for: index, ranges: first.pageRanges, count: count) == second)
        #expect(ProofreadPagination.turn(second, by: 1, count: count) == second)

        let edits = ProofreadModel(pages: restoration.pages, index: 0)
        let segment = try #require(edits.pages[0]?.html?.segments.first)
        edits.replaceSegment(segment.id, with: "校订后可搜索的标题", on: 0)
        let before = restoration.webRenders
        try await restoration.save(edits.pages, pageIDs: sources.map(\.id), identity: identity,
                                   sources: sources, style: .standard, cache: store.cache)
        try await waitForPDF(restoration, after: first.id)
        let pdf = try #require(restoration.artifact.flatMap { PDFDocument(url: $0.url) })
        #expect(pdf.pageCount == 2)
        let page = try #require(pdf.page(at: 0))
        let text = try #require(page.string)
        #expect(text.contains("校订后可搜索的标题"))
        #expect(text.contains("纸页留着光"))
        #expect(text.contains("风景"))
        #expect(!text.unicodeScalars.contains { (0x2E80...0x2FDF).contains($0.value) })
        #expect(pdf.page(at: 1)?.string?.contains("第二份底稿") == true)
        for box in [PDFDisplayBox.mediaBox, .cropBox] {
            #expect(page.bounds(for: box).width == 393)
            #expect(abs(page.bounds(for: box).height - 524.4) < 0.001)
        }
        #expect(restoration.webRenders == before + 1)
        #expect(errors.isEmpty)
    }

    private func waitForPDF(_ restoration: AIRestoration, after previous: UUID? = nil) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if let artifact = restoration.artifact, artifact.id != previous { return }
            if restoration.renderError != nil { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw CocoaError(.fileReadUnknown)
    }
}
