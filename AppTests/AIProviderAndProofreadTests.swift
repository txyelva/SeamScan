import ScanSewAppCore
import os
import LibraryKit
import PDFKit
import ScanKit
import Testing
import UIKit
@testable import ScanSew

@MainActor
struct AIProviderAndProofreadTests {
    @Test("重复配置不会导致启动失败，客户端不改变调用方会话设置")
    func duplicateProviderAndSessionIsolation() throws {
        let suite = "ProviderIsolation.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = VisionProvider(name: "first", group: .custom, baseURL: "https://fixture.invalid")
        let second = VisionProvider(name: "second", group: .custom, baseURL: "https://fixture.invalid")
        defaults.set(try JSONEncoder().encode([first, first, second]), forKey: "ai.vision.providers")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 17
        configuration.httpShouldSetCookies = true
        let store = AIProviderStore(defaults: defaults, keychain: AIKeychain(service: suite),
                                    client: VisionAPIClient(configuration: configuration))
        #expect(store.providers == [first, second])
        #expect(configuration.timeoutIntervalForRequest == 17)
        #expect(configuration.httpShouldSetCookies)
    }

    @Test("沿用应用标识可读取旧服务中的配置，其他服务保持隔离")
    func bundleKeychainService() throws {
        let bundleID = try #require(Bundle.main.bundleIdentifier)
        let original = AIKeychain(service: bundleID + ".ai-provider")
        let other = AIKeychain(service: bundleID + ".other.ai-provider")
        let id = UUID()
        let sample = UUID().uuidString
        try original.write(sample, for: id)
        defer { try? original.remove(id) }
        #expect(try AIKeychain().read(id) == sample)
        #expect(try other.read(id) == nil)
        try AIKeychain().remove(id)
        #expect(try original.read(id) == nil)
    }

    @Test("钥匙串存取、更新和移除，配置仅保留脱敏状态")
    func keychainRoundTrip() throws {
        let name = "AIProviderAndProofreadTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        let keychain = AIKeychain(service: name)
        let store = AIProviderStore(defaults: defaults, keychain: keychain)
        let provider = VisionProvider(name: "fixture", group: .custom, baseURL: "https://fixture.invalid")
        defer {
            try? keychain.remove(provider.id)
            defaults.removePersistentDomain(forName: name)
        }
        try store.save(provider, key: "fixture-secret-ab12", removeKey: false)
        #expect(store.keyLabels[provider.id] == "已配置 · ••••ab12")
        #expect(try store.key(for: provider.id) == "fixture-secret-ab12")
        let metadata = try #require(defaults.data(forKey: "ai.vision.providers"))
        #expect(!String(decoding: metadata, as: UTF8.self).contains("fixture-secret"))
        try store.save(provider, key: "changed-key-zy34", removeKey: false)
        #expect(try keychain.read(provider.id) == "changed-key-zy34")
        try store.save(provider, key: nil, removeKey: true)
        #expect(try keychain.read(provider.id) == nil)
        #expect(store.keyLabels[provider.id] == nil)
        #expect(store.providers == [provider])
        #expect(AIKeychain.masked("abc") == "已配置 · ••••")
    }

    @Test("非法模型输出保留待重试页，校对本地重绘和重开命中缓存")
    func locallyProofread() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "AIRestore.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let keychain = AIKeychain(service: suite)
        let cache = AIRestoreCache(root: root.appending(path: "cache"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [InvalidFirstRestore.self]
        let store = AIProviderStore(defaults: defaults, keychain: keychain,
                                    client: VisionAPIClient(configuration: configuration), cache: cache)
        let model = VisionModel(id: "vision", supportsVision: true)
        let provider = VisionProvider(name: "fixture", group: .plan, baseURL: "https://fixture.invalid/\(UUID())", models: [model])
        defer {
            try? keychain.remove(provider.id)
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let library = try LibraryStore(inMemory: true, rootDirectory: root.appending(path: "library"))
        let image = try #require(CGContext(data: nil, width: 400, height: 620, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        let doc = try await library.createDocument(title: "校对样张", pageCount: 1) { _ in image }
        let scan = try #require(doc.orderedPages.first)
        let recognition = RecognizedText(lines: [
            .init(text: "Original Heading", boundingBox: CGRect(x: 0.13, y: 0.80, width: 0.57, height: 0.06), confidence: 1),
            .init(text: "Depot", boundingBox: CGRect(x: 0.14, y: 0.63, width: 0.23, height: 0.042), confidence: 1)
        ], isCanonicalBookOCR: true)
        try library.saveRecognition(text: recognition.plainText, layout: JSONEncoder().encode(recognition), for: scan)
        let identity = EbookKey(document: doc, library: library)
        let pages = ScanExport.pages(for: doc, in: library)
        let original = try Data(contentsOf: pages[0].imageURL)
        try store.save(provider, key: "fixture-key", removeKey: false)
        let controller = AIRestoration(exportsDirectory: root.appending(path: "exports"))
        let request = AIRestoration.Request(provider: provider, model: model, indices: [0])
        controller.start(request, identity: identity, sources: pages, store: store, style: .standard) {
            Issue.record(Comment(rawValue: $0))
        }
        try await waitUntil { !controller.working }
        #expect(controller.failures[0]?.contains("有效的页面结构") == true)
        #expect(controller.artifact == nil)

        controller.start(request, identity: identity, sources: pages, store: store, style: .standard) {
            Issue.record(Comment(rawValue: $0))
        }
        try await waitUntil { !controller.working && !controller.rendering }
        #expect(controller.failures.isEmpty)
        let before = try #require(controller.artifact)
        #expect(PDFDocument(url: before.url)?.findString("Original Heading", withOptions: []).count == 1)
        #expect(PDFDocument(url: before.url)?.findString("Depot", withOptions: []).count == 1)

        // Removing the key makes it impossible for editing or reopening to call the API.
        try store.save(provider, key: nil, removeKey: true)
        var corrected = controller.pages
        let html = try #require(corrected[0]?.html)
        #expect(html.segments.map(\.text) == ["Original Heading", "Depot"])
        corrected[0]?.html = try html.replacing([html.segments[0].id: "Revised Heading!"])
        try await controller.save(corrected, pageIDs: pages.map(\.id), identity: identity,
                                  sources: pages, style: .standard, cache: cache)
        try await waitUntil { !controller.rendering }
        let after = try #require(controller.artifact)
        #expect(after.url.lastPathComponent == "校对样张-AI还原版.pdf")
        #expect(PDFDocument(url: after.url)?.findString("Revised Heading!", withOptions: []).count == 1)
        #expect(PDFDocument(url: after.url)?.findString("Original Heading", withOptions: []).isEmpty == true)
        #expect(try Data(contentsOf: pages[0].imageURL) == original)

        let reopened = AIRestoration(exportsDirectory: root.appending(path: "reopened"))
        await reopened.open(identity, sources: pages, cache: cache, style: .standard)
        try await waitUntil { !reopened.rendering }
        #expect(reopened.pages == corrected)
        #expect(reopened.artifact != nil)
        try await store.clearCache()
        let cleared = AIRestoration(exportsDirectory: root.appending(path: "cleared"))
        await cleared.open(identity, sources: pages, cache: cache, style: .standard)
        #expect(!cleared.hasPages)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(15)
        while !predicate(), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(predicate())
    }
}

nonisolated private final class InvalidFirstRestore: URLProtocol, @unchecked Sendable {
    private static let requests = OSAllocatedUnfairLock(initialState: Set<String>())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client,
              url.host == "fixture.invalid", request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let first = Self.requests.withLock { $0.insert(url.path).inserted }
        let manuscript = first ? "not a page" : """
        <style>h1{font-size:20px;margin:30px 40px 8px}p{margin:0 40px}</style>
        <article class="page"><h1>Original Heading</h1><p>Depot</p></article>
        """
        let body = try! JSONSerialization.data(withJSONObject: ["choices": [
            ["message": ["content": manuscript], "finish_reason": "stop"]
        ]])
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: body)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
struct AIRestoreSchedulingTests {
    @Test("三路并发，瞬时故障后退避一次并降为串行", arguments: [VisionAPIError.rateLimit, .transport])
    func throttling(transient: VisionAPIError) async throws {
        let fixture = RestoreScheduleFixture(error: transient)
        var slowed = 0
        var completed: [Int] = []
        try await AIRestoration.process(Array(0..<7), backoff: .milliseconds(5), onSlow: {
            slowed += 1
        }, restore: { index in
            try await fixture.restore(index)
        }, onResult: { index, result in
            _ = try result.get()
            completed.append(index)
        })
        let snapshot = await fixture.snapshot()
        #expect(slowed == 1)
        #expect(snapshot.peak == 3)
        #expect(snapshot.laterPeak == 1)
        #expect(snapshot.attempts[0] == 2)
        #expect(snapshot.attempts.count == 7)
        #expect(completed.sorted() == Array(0..<7))
    }

    @Test("全局错误取消在途页并停止调度", arguments: [
        VisionAPIError.unauthorized, .endpointMismatch, .unsupportedImage
    ])
    func circuitBreaker(fatal: VisionAPIError) async throws {
        let fixture = RestoreScheduleFixture(error: fatal)
        var errors: [VisionAPIError] = []
        try await AIRestoration.process(Array(0..<9), onSlow: {
            Issue.record("全局错误不应重试")
        }, restore: { index in
            try await fixture.restore(index)
        }, onResult: { _, result in
            if case let .failure(error) = result, let error = error as? VisionAPIError { errors.append(error) }
        })
        let snapshot = await fixture.snapshot()
        #expect(errors == [fatal])
        #expect(Set(snapshot.attempts.keys) == [0, 1, 2])
        #expect(snapshot.cancelled == 2)
    }
}

private actor RestoreScheduleFixture {
    private let error: VisionAPIError
    private var peak = 0
    private var laterPeak = 0
    private var active = 0
    private var attempts: [Int: Int] = [:]
    private var cancelled = 0

    init(error: VisionAPIError) { self.error = error }

    func restore(_ index: Int) async throws -> AIRestoredPage {
        attempts[index, default: 0] += 1
        let initial = index < 3 && attempts[index] == 1
        active += 1
        defer { active -= 1 }
        peak = max(peak, active)
        if !initial { laterPeak = max(laterPeak, active) }
        do {
            while attempts.keys.count < 3 { try await Task.sleep(for: .milliseconds(1)) }
            if initial && index == 0 { throw error }
            try await Task.sleep(for: error.stopsRestoration ? .seconds(10) : .milliseconds(40))
        } catch is CancellationError {
            cancelled += 1
            throw CancellationError()
        }
        return AIRestoredPage(replica: ReplicaPage(recognition: []))
    }

    func snapshot() -> (peak: Int, laterPeak: Int, attempts: [Int: Int], cancelled: Int) {
        (peak, laterPeak, attempts, cancelled)
    }
}
