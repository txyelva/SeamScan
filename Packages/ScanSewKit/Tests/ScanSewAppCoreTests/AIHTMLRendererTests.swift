#if os(macOS)
import Foundation
import PDFKit
import ScanKit
import ScanSewAppCore
import Testing

@MainActor
struct AIHTMLRendererTests {
    @Test(.timeLimit(.minutes(1)))
    func offlineVectorPageUsesExactBoxesAndSearchableChinese() async throws {
        let scratch = try StitchWorkspace()
        let renderer = AIHTMLRenderer(directory: scratch.url)
        defer { renderer.tearDown() }
        let canvas = CGSize(width: 393, height: 524.4)
        let html = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline' file:; font-src file:">
        <style>
        @font-face { font-family: Replica; src: url(fonts/ScanSewNotoSerifSC-Regular.ttf); }
        body { font-family: Replica; font-size: 20px; }
        </style>
        <main>本地正文 山川人工 文庫復刻</main>
        """
        let result = try await renderer.render(html: html, canvas: canvas)
        let pdf = try #require(PDFDocument(data: result.pdf))
        #expect(pdf.pageCount == 1)
        let page = try #require(pdf.page(at: 0))
        for box in [PDFDisplayBox.mediaBox, .cropBox] {
            let bounds = page.bounds(for: box)
            #expect(bounds.origin == .zero)
            #expect(abs(bounds.width - canvas.width) < 0.001)
            #expect(abs(bounds.height - canvas.height) < 0.001)
        }
        let text = try #require(page.string)
        #expect(text.contains("本地正文"))
        #expect(text.contains("山川人工"))
        #expect(!text.unicodeScalars.contains { (0x2F00...0x2FD5).contains($0.value) || $0.value == 0xFFFD })
    }

    @Test("实际 WebKit 和 PDF 合并保留两种破折号码位及统一汉字", .timeLimit(.minutes(1)),
          arguments: [ReflowStyle.Paper.warm, .modern])
    func exportedCMapPreservesDashesAndUnifiedIdeographs(paper: ReflowStyle.Paper) async throws {
        let scratch = try StitchWorkspace()
        let renderer = AIHTMLRenderer(directory: scratch.url)
        defer { renderer.tearDown() }
        let canvas = CGSize(width: 393, height: 524.4)
        let html = try AIHTMLPage.parse("""
        <article style="padding:20px">
          <h1>标题—青</h1>
          <p>常规—门，横线―龜，文手目，风页。</p>
        </article>
        """)
        let result = try await renderer.render(html: html.document(canvas: canvas, appearance: .init(paper: paper)),
                                               canvas: canvas)
        let pdf = try #require(PDFDocument(data: result.pdf))
        let page = try #require(pdf.page(at: 0))
        let output = scratch.url.appending(path: "assembled.pdf")
        try AIHTMLRenderer.assemble([page], to: output)
        let assembled = try #require(PDFDocument(url: output))
        #expect(assembled.pageCount == 1)
        for document in [pdf, assembled] {
            let text = try #require(document.page(at: 0)?.string)
            let dashes = text.unicodeScalars.map(\.value).filter { $0 == 0x2014 || $0 == 0x2015 }
            #expect(dashes == [0x2014, 0x2014, 0x2015])
            #expect(document.findString("标题—青", withOptions: []).count == 1)
            #expect(document.findString("常规—门", withOptions: []).count == 1)
            #expect(document.findString("横线―龜", withOptions: []).count == 1)
            #expect(text.contains("文手目，风页。"))
            #expect(!text.unicodeScalars.contains { (0x2E80...0x2FDF).contains($0.value) || $0.value == 0xFFFD })
        }
    }
}
#endif
