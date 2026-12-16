import ScanSewAppCore
import LibraryKit
import os
import PDFKit
import ScanKit
import Testing
import UIKit
@testable import ScanSew

/// Build 17: AI pages are sanitized HTML rendered to vector PDF by an offline WKWebView.
@MainActor
@Suite(.serialized)
struct AIHTMLRenderTests {
    @Test("多页 AI 出版级 PDF：1 页对 1 页、文字可检索、思源宋体内嵌、插图裁入、封面保真、溢出压回单页")
    func publicationPDF() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let controller = AIRestoration(exportsDirectory: fixture.root.appending(path: "exports"))
        controller.start(fixture.request(model: "vision"), identity: fixture.identity, sources: fixture.pages,
                         store: fixture.store, style: .standard) { Issue.record(Comment(rawValue: $0)) }
        try await waitUntil(seconds: 60) { !controller.working && !controller.rendering && controller.artifact != nil }
        #expect(controller.failures.isEmpty)
        #expect(controller.completedRuns == 1)
        #expect(RenderFixtureProtocol.requests.withLock { $0 } == 3, "封面在本机保留原图，不发请求")

        let artifact = try #require(controller.artifact)
        #expect(artifact.url.lastPathComponent == "渲染样张-AI还原版.pdf")
        #expect(artifact.pageRanges == [1...1, 2...2, 3...3, 4...4])
        let pdf = try #require(PDFDocument(url: artifact.url))
        #expect(pdf.pageCount == 4)
        for (index, source) in fixture.pages.enumerated() {
            let page = try #require(pdf.page(at: index))
            let bounds = page.bounds(for: .mediaBox)
            let canvas = try AIHTMLPage.canvas(for: source.imageURL)
            #expect(abs(bounds.width - canvas.width) < 1 && abs(bounds.height - canvas.height) < 1, "第 \(index + 1) 页尺寸 \(bounds)")
        }
        // Cover: the scan itself, no text layer.
        let coverText = pdf.page(at: 0)?.string ?? ""
        #expect(coverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(Self.hasImage(pdf.page(at: 0)))
        // Vector text: searchable, copyable.
        for (text, page) in [("目", 1), ("晨间记录", 1), ("河岸观测手记", 2), ("东栈道", 2), ("可以看清芦苇倒影", 2),
                             ("北岸巡查摘录", 3), ("第 16 段记录", 3)] {
            let pagesWithHit = pdf.findString(text, withOptions: []).compactMap { $0.pages.first }.map { pdf.index(for: $0) }
            #expect(pagesWithHit.contains(page), "\(text) 应在第 \(page + 1) 页")
        }
        let tableText = pdf.page(at: 2)?.string ?? ""
        #expect(!tableText.contains("evil") && !tableText.contains("fetch") && !tableText.contains("alert"))
        // The crop is placed as an image on the table page.
        #expect(Self.hasImage(pdf.page(at: 2)))
        // Bundled Noto Serif SC is embedded; the overflow page was scaled back into one page.
        let data = try Data(contentsOf: artifact.url)
        #expect(data.range(of: Data("ScanSewNotoSerifSC".utf8)) != nil || data.range(of: Data("NotoSerifSC".utf8)) != nil)
        let overflow = try #require(controller.fitScales[3])
        #expect(overflow < 0.99 && overflow >= 0.4, "溢出页缩放 \(overflow)")
        #expect((controller.fitScales[1] ?? 0) > 0.99)
        #expect(controller.plainText(at: 2)?.contains("点位\t水位\t备注") == true)
        #expect(controller.plainText(at: 0) == nil)

        // Paper switch: local re-render only, cached HTML, zero new requests.
        let before = RenderFixtureProtocol.requests.withLock { $0 }
        let started = ContinuousClock.now
        controller.render(fixture.identity, sources: fixture.pages, style: .init(paper: .modern))
        try await waitUntil(seconds: 30) { !controller.rendering && controller.renderedStyle == .init(paper: .modern) }
        let paperSwitch = started.duration(to: .now)
        #expect(RenderFixtureProtocol.requests.withLock { $0 } == before)
        let modernArtifact = try #require(controller.artifact)
        let modern = try #require(PDFDocument(url: modernArtifact.url))
        #expect(modern.pageCount == 4)
        #expect(modern.findString("河岸观测手记", withOptions: []).count >= 1)
        #expect(paperSwitch < .seconds(20))
        print("[ai-html] paper switch ms:", paperSwitch.components.seconds * 1000 + paperSwitch.components.attoseconds / 1_000_000_000_000_000,
              "fit:", controller.fitScales.sorted { $0.key < $1.key }.map { String(format: "%.3f", $0.value) })

        // Proofread one block; only that page renders again; no request.
        let renders = controller.webRenders
        var edited = controller.pages
        let html = try #require(edited[2]?.html)
        let heading = try #require(html.segments.first { $0.text == "河岸观测手记" })
        edited[2]?.html = try html.replacing([heading.id: "REVIEW PLUS 校对标题"])
        try await controller.save(edited, pageIDs: fixture.pages.map(\.id), identity: fixture.identity,
                                  sources: fixture.pages, style: .init(paper: .modern), cache: fixture.store.cache)
        try await waitUntil(seconds: 30) { !controller.rendering }
        #expect(controller.webRenders == renders + 1)
        #expect(RenderFixtureProtocol.requests.withLock { $0 } == before)
        let revisedArtifact = try #require(controller.artifact)
        let revised = try #require(PDFDocument(url: revisedArtifact.url))
        #expect(revised.findString("REVIEW PLUS 校对标题", withOptions: []).count == 1)
        #expect(revised.findString("河岸观测手记", withOptions: []).isEmpty)
        #expect(controller.plainText(at: 2)?.contains("REVIEW PLUS 校对标题") == true)

        // Reopen from cache without any request.
        let reopened = AIRestoration(exportsDirectory: fixture.root.appending(path: "reopened"))
        await reopened.open(fixture.identity, sources: fixture.pages, cache: fixture.store.cache, style: .standard)
        try await waitUntil(seconds: 30) { !reopened.rendering && reopened.artifact != nil }
        #expect(reopened.pages == edited)
        #expect(RenderFixtureProtocol.requests.withLock { $0 } == before)

        #if DEBUG
        try? FileManager.default.copyItem(at: artifact.url, to: URL.temporaryDirectory.appending(path: "build17-ai-html-sample.pdf"))
        #endif
    }

    @Test("运行期模型拒收图片：自动取消识图标记、熔断并提示换同供应商模型")
    func runtimeRejection() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let controller = AIRestoration(exportsDirectory: fixture.root.appending(path: "exports"))
        controller.start(fixture.request(model: "text-only"), identity: fixture.identity, sources: fixture.pages,
                         store: fixture.store, style: .standard) { Issue.record(Comment(rawValue: $0)) }
        try await waitUntil(seconds: 30) { !controller.working }
        let rejected = try #require(controller.rejectedModel)
        #expect(rejected.model.id == "text-only")
        #expect(rejected.indices == Set(0..<4))
        #expect(controller.failures.values.contains { $0.contains("更换支持识图的模型") })
        #expect(controller.completedRuns == 0)
        let provider = try #require(fixture.store.providers.first)
        #expect(provider.models.first { $0.id == "text-only" }?.supportsVision == false)
        #expect(provider.models.first { $0.id == "vision" }?.supportsVision == true)
        #expect(fixture.store.selectableProviders.map(\.id) == [provider.id])
        // Reloading keeps the runtime verdict: the one-time migration does not reopen it.
        let reloaded = AIProviderStore(defaults: fixture.defaults, keychain: fixture.keychain)
        #expect(reloaded.providers.first?.models.first { $0.id == "text-only" }?.supportsVision == false)
    }

    @Test("老配置升级：已拉取的模型全部放开可选，只做一次")
    func openModelsMigration() throws {
        let suite = "AIMigration.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ids = ["k3", "k3-256k", "k3.1-pro", "k3.1-pro-highspeed", "kimi-for-coding", "kimi-for-coding-highspeed"]
        let legacy = VisionProvider(name: "Kimi Code 编程计划", group: .plan, baseURL: "https://api.kimi.com/coding/v1",
                                    models: ids.enumerated().map { .init(id: $1, visible: $0 == 0, supportsVision: $0 == 0) })
        defaults.set(try JSONEncoder().encode([legacy]), forKey: "ai.vision.providers")
        let store = AIProviderStore(defaults: defaults, keychain: AIKeychain(service: suite))
        #expect(store.providers[0].models.map(\.id) == ids)
        #expect(store.providers[0].models.allSatisfy { $0.visible && $0.supportsVision })
        #expect(defaults.bool(forKey: AIProviderStore.openModelsMigrationKey))
        #expect(VisionModel(id: "new").supportsVision && VisionModel(id: "new").visible)
    }

    @Test("离线沙盒：未清洗的外链、脚本、跳转全部拦截，仍输出单页矢量 PDF")
    func offlineSandbox() async throws {
        let renderer = AIHTMLRenderer(directory: URL.temporaryDirectory.appending(path: "render-\(UUID())"))
        defer { renderer.tearDown() }
        let canvas = CGSize(width: 393, height: 524.4)
        let hostile = """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="refresh" content="0;url=https://example.com/">
        <link rel="stylesheet" href="https://example.com/x.css">
        <script>document.title='ran';document.body.innerHTML='<p>SCRIPT RAN</p>'</script>
        <style>body{margin:0;font-size:14px}</style></head>
        <body><p>本地正文 OFFLINE</p><img src="https://example.com/pixel.png"><iframe src="https://example.com/"></iframe>
        <a href="https://example.com/" id="x">外链</a><script>location.href='https://example.com/'</script></body></html>
        """
        let page = try await renderer.render(html: hostile, canvas: canvas)
        let pdf = try #require(PDFDocument(data: page.pdf))
        #expect(pdf.pageCount == 1)
        let text = pdf.page(at: 0)?.string ?? ""
        #expect(text.contains("本地正文 OFFLINE"))
        #expect(!text.contains("SCRIPT RAN"))
        let bounds = try #require(pdf.page(at: 0)).bounds(for: .mediaBox)
        #expect(abs(bounds.width - 393) < 1 && abs(bounds.height - 524.4) < 1)
        let deadline = ContinuousClock.now + .seconds(2)
        while renderer.blockedRequests == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        print("[ai-html] blocked navigations:", renderer.blockedRequests)
    }

    private static func hasImage(_ page: PDFPage?) -> Bool {
        guard let page, let data = page.dataRepresentation else { return false }
        return data.range(of: Data("/Image".utf8)) != nil
    }

    private func waitUntil(seconds: Int, _ predicate: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(seconds)
        while !predicate(), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(40))
        }
        try #require(predicate())
    }
}

@MainActor
private struct Fixture {
    let root: URL
    let defaults: UserDefaults
    let suite: String
    let keychain: AIKeychain
    let store: AIProviderStore
    let provider: VisionProvider
    let identity: EbookKey
    let pages: [ScanExportPage]

    func request(model: String) -> AIRestoration.Request {
        AIRestoration.Request(provider: provider, model: provider.models.first { $0.id == model }!, indices: Set(0..<4))
    }

    func tearDown() {
        try? keychain.remove(provider.id)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    static func make() async throws -> Fixture {
        RenderFixtureProtocol.requests.withLock { $0 = 0 }
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "AIHTML.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let keychain = AIKeychain(service: suite)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RenderFixtureProtocol.self]
        let store = AIProviderStore(defaults: defaults, keychain: keychain,
                                    client: VisionAPIClient(configuration: configuration),
                                    cache: AIRestoreCache(root: root.appending(path: "cache")))
        let provider = VisionProvider(name: "fixture", group: .plan, baseURL: "https://render.invalid/v1",
                                      models: [.init(id: "text-only"), .init(id: "vision")])
        try store.save(provider, key: "fixture-key", removeKey: false)
        let library = try LibraryStore(inMemory: true, rootDirectory: root.appending(path: "library"))
        let images = [cover(), page(lines: ["目 录", "第一章 晨间记录 1"]),
                      page(lines: ["河岸观测手记", "东栈道 1.2 米"], illustration: true),
                      page(lines: ["北岸巡查摘录", "北岸的堤坝在入冬后显得格外安静。"])]
        let document = try await library.createDocument(title: "渲染样张", pageCount: images.count) { images[$0] }
        let ocr = [["封面"], ["目 录", "第一章 晨间记录 1"], ["河岸观测手记", "东栈道 1.2 米"], ["北岸巡查摘录", "北岸的堤坝在入冬后显得格外安静。"]]
        for (index, scan) in document.orderedPages.enumerated() {
            let lines = ocr[index].enumerated().map { row, text in
                RecognizedText.Line(text: text, boundingBox: CGRect(x: 0.1, y: 0.85 - Double(row) * 0.08, width: 0.6, height: 0.04),
                                    confidence: 1)
            }
            let recognition = RecognizedText(lines: lines, isCanonicalBookOCR: true)
            try library.saveRecognition(text: recognition.plainText, layout: JSONEncoder().encode(recognition), for: scan)
        }
        return Fixture(root: root, defaults: defaults, suite: suite, keychain: keychain, store: store,
                       provider: provider, identity: EbookKey(document: document, library: library),
                       pages: ScanExport.pages(for: document, in: library))
    }

    private static func canvas(_ draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: 900, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.96, green: 0.93, blue: 0.86, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 1200))
        draw(context)
        return context.makeImage()!
    }

    private static func cover() -> CGImage {
        canvas { context in
            context.setFillColor(red: 0.07, green: 0.29, blue: 0.33, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 1200))
            context.setFillColor(red: 0.95, green: 0.62, blue: 0.18, alpha: 1)
            context.fillEllipse(in: CGRect(x: 470, y: 700, width: 330, height: 330))
        }
    }

    private static func page(lines: [String], illustration: Bool = false) -> CGImage {
        canvas { context in
            context.setFillColor(gray: 0.15, alpha: 1)
            // Bar widths follow the text so each page hashes differently, like real scans.
            for (row, text) in lines.enumerated() {
                context.fill(CGRect(x: 90, y: 1020 - row * 96, width: min(720, 40 + text.count * 34), height: 36))
            }
            if illustration {
                // Matches data-crop 0.1,0.6583,0.3333,0.1333 (top-left origin).
                context.setFillColor(red: 0.27, green: 0.45, blue: 0.50, alpha: 1)
                context.fill(CGRect(x: 90, y: 1200 - 790 - 160, width: 300, height: 160))
            }
        }
    }
}

nonisolated private final class RenderFixtureProtocol: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock(initialState: 0)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let url = request.url, let client, url.host == "render.invalid",
                  request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key",
                  let data = request.httpBody ?? readStream(),
                  let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  body["max_tokens"] as? Int == 16_384,
                  let messages = body["messages"] as? [[String: Any]],
                  let content = messages.last?["content"] as? [[String: Any]],
                  let prompt = content.last?["text"] as? String else { throw URLError(.badURL) }
            Self.requests.withLock { $0 += 1 }
            let status: Int
            let payload: [String: Any]
            if body["model"] as? String == "text-only" {
                status = 422
                payload = ["error": ["message": "Image input is not supported by this model"]]
            } else {
                status = 200
                payload = ["choices": [["finish_reason": "stop", "message": ["content": AIRestoreAcceptance.htmlReply(prompt)]]]]
            }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: payload))
            client.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private func readStream() -> Data? {
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return count == 0 ? data : nil }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}
