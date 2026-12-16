import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import ScanKit
import Testing

@Suite("AI 视觉还原")
struct AIRestoreTests {
    @Test("三组中每个预设保留独立 Base URL，切换协议保留两份地址")
    func presets() throws {
        let catalog = VisionProvider.presets
        #expect(catalog.count(where: { $0.group == .plan }) == 9)
        #expect(catalog.count(where: { $0.group == .metered }) == 13)
        #expect(catalog.count(where: { $0.group == .custom }) == 2)
        let seen = Set(catalog.map(\.baseURL))
        #expect(seen.isSuperset(of: [
            "https://ark.cn-beijing.volces.com/api/coding/v3", "https://ark.cn-beijing.volces.com/api/plan/v3",
            "https://api.kimi.com/coding/v1", "https://open.bigmodel.cn/api/coding/paas/v4",
            "https://api.z.ai/api/coding/paas/v4", "https://coding.dashscope.aliyuncs.com/v1",
            "https://token-plan.cn-beijing.maas.aliyuncs.com/compatible-mode/v1",
            "https://api.lkeap.cloud.tencent.com/coding/v3", "https://token-plan-cn.xiaomimimo.com/v1",
            "https://ark.cn-beijing.volces.com/api/v3", "https://api.moonshot.cn/v1", "https://api.moonshot.ai/v1",
            "https://api.minimaxi.com/v1", "https://api.minimax.io/v1", "https://api.openai.com/v1",
            "https://api.anthropic.com", "https://generativelanguage.googleapis.com/v1beta/openai",
            "https://dashscope.aliyuncs.com/compatible-mode/v1", "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
            "https://open.bigmodel.cn/api/paas/v4", "https://api.siliconflow.cn/v1", "https://openrouter.ai/api/v1"
        ]))
        for (path, expected) in [
            ("volces.com/api/coding/v3", "/api/coding/v1/messages"),
            ("volces.com/api/plan/v3", "/api/plan/v1/messages"),
            ("kimi.com/coding/v1", "/coding/v1/messages"),
            ("bigmodel.cn/api/coding/paas/v4", "/api/anthropic/v1/messages"),
            ("coding.dashscope.aliyuncs.com/v1", "/apps/anthropic/v1/messages"),
            ("token-plan.cn-beijing.maas.aliyuncs.com/compatible-mode/v1", "/apps/anthropic/v1/messages"),
            ("lkeap.cloud.tencent.com/coding/v3", "/coding/anthropic/v1/messages"),
            ("xiaomimimo.com/v1", "/anthropic/v1/messages")
        ] {
            var provider = try #require(catalog.first { $0.baseURL.hasSuffix(path) })
            let original = provider.baseURL
            #expect(provider.group == .plan)
            provider.selectAPI(.anthropic)
            #expect(try provider.endpoint().path == expected)
            provider.selectAPI(.openAI)
            #expect(provider.baseURL == original)
        }
        let ark = try #require(catalog.first { $0.name == "火山方舟 API" })
        #expect(ark.group == .metered)
        #expect(ark.models.map(\.id) == ["doubao-seed-2-1-pro-260915", "doubao-seed-2-1-lite-260915"])
        #expect(ark.models.allSatisfy { $0.visible && $0.supportsVision })
        var custom = VisionProvider(name: "fixture", group: .custom, baseURL: "https://other.example/v1/?key=secret")
        #expect(throws: VisionAPIError.invalidEndpoint) { try custom.endpoint() }
        custom.baseURL = "https://other.example/v1/"
        custom.api = .anthropic
        #expect(try custom.endpoint().path == "/v1/messages")
    }

    @Test("双协议发送图片和鉴权，OpenAI 可拉取模型，测试请求有 32 像素合成图")
    func requestBodies() async throws {
        let client = mockClient()
        let open = VisionProvider(name: "Chat", group: .custom, baseURL: "https://fixture.invalid/chat/v1")
        var messages = VisionProvider(name: "Messages", group: .custom, api: .anthropic, baseURL: "https://fixture.invalid/msg")
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        #expect(try await client.models(provider: open, key: "fixture-key") == ["vision-model"])
        #expect(try await client.complete(provider: open, model: "vision-model", key: "fixture-key",
                                          instruction: "rules", prompt: "reference", image: jpeg) == "verified")
        #expect(try await client.complete(provider: messages, model: "vision-model", key: "fixture-key",
                                          instruction: "rules", prompt: "reference", image: jpeg) == "verified")
        _ = try await client.test(provider: open, model: "vision-model", key: "fixture-key")
        messages.bearerForAnthropic = true
        _ = try await client.test(provider: messages, model: "vision-model", key: "fixture-key")
    }

    @Test("上传 JPEG 长边 1440，彩色封面与无字页不请求供应商")
    func lightweightUploadAndLocalPages() async throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(CGContext(data: nil, width: 1700, height: 2200, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func write(red: CGFloat, green: CGFloat, blue: CGFloat) throws {
            context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 1700, height: 2200))
            let image = try #require(context.makeImage())
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
        }
        let ocr = RecognizedText(lines: [
            .init(text: "FIREANBLOOB", boundingBox: CGRect(x: 0.1, y: 0.8, width: 0.7, height: 0.04), confidence: 1)
        ], isCanonicalBookOCR: true)
        let provider = VisionProvider(name: "fixture", group: .custom, baseURL: "https://fixture.invalid/chat/v1")
        let client = mockClient()
        try write(red: 1, green: 1, blue: 1)
        let restored = try await AIRestorePipeline.restore(url: url, savedOCR: ocr, client: client,
                                                           provider: provider, modelID: "vision-model", key: "fixture-key")
        #expect(restored.replica?.lines.first?.text == "FIRE AND BLOOD")

        var trap = provider
        trap.baseURL = "https://fixture.invalid/401"
        let blank = try await AIRestorePipeline.restore(url: url, savedOCR: nil, client: client,
                                                        provider: trap, modelID: "vision-model", key: "fixture-key")
        #expect(blank.replica?.lines.isEmpty == true)
        try write(red: 0.8, green: 0.05, blue: 0.2)
        let cover = try await AIRestorePipeline.restore(url: url, savedOCR: ocr, client: client,
                                                        provider: trap, modelID: "vision-model", key: "fixture-key")
        #expect(cover.replica?.lines.first?.text == "FIREANBLOOB")
    }

    @Test("供应商错误分类不会回显响应正文")
    func errors() async throws {
        let client = mockClient()
        for (path, error): (String, VisionAPIError) in [
            ("401", .unauthorized), ("429", .rateLimit), ("404", .endpointMismatch), ("400", .unsupportedImage)
        ] {
            let provider = VisionProvider(name: path, group: .custom, baseURL: "https://fixture.invalid/\(path)")
            await #expect(throws: error) {
                try await client.complete(provider: provider, model: "vision-model", key: "fixture-key",
                                          instruction: "rules", prompt: "reference", image: Data([1]))
            }
        }
    }

    @Test("合法 JSON 和围栏可读，未知类型、错列和越界区域返回可重试错误")
    func schema() throws {
        let raw = #"{"blocks":[{"type":"table","table":{"header":["A","B"],"rows":[["1","2"]]}},{"type":"illustration","region":{"x":0.2,"y":0.1,"width":0.4,"height":0.3}}]}"#
        let page = try AIRestoredPage.parse(raw)
        #expect(try AIRestoredPage.parse("Result:\n```json\n" + raw + "\n```") == page)
        #expect(try ReflowLayout.restored(page).plainText.contains("A\tB\n1\t2"))
        for invalid in ["{", #"{"blocks":[]}"#, raw.replacingOccurrences(of: #"["1","2"]"#, with: #"["1"]"#),
                        raw.replacingOccurrences(of: "0.4", with: "1.4"), raw.replacingOccurrences(of: "table", with: "unknown")] {
            #expect(throws: AIRestoreError.self) { try AIRestoredPage.parse(invalid) }
        }
    }

    @Test("缓存跨实例命中，校对按文档与模型隔离，清空使旧写入失效")
    func cache() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let page = AIRestoredPage(blocks: [.init(type: .paragraph, text: "原稿")])
        let key = AIRestoreCacheKey(pageHash: "page-hash", providerID: UUID(), modelID: "model")
        let cache = AIRestoreCache(root: root)
        let generation = await cache.generation
        try await cache.save(page, for: key, generation: generation)
        var draft = AIRestoreCache.Draft(providerID: key.providerID, modelID: key.modelID)
        let edited = AIRestoredPage(blocks: [.init(type: .paragraph, text: "校对稿")])
        let documentID = UUID()
        let scanPageID = UUID()
        draft.edits[scanPageID] = .init(key: key, page: edited)
        try await cache.save(draft, documentID: documentID, generation: generation)
        try await cache.save(.init(providerID: UUID(), modelID: "other"), documentID: documentID, generation: generation)
        let reopened = AIRestoreCache(root: root)
        #expect(await reopened.page(for: key) == page)
        #expect(await reopened.draft(documentID: documentID)?.modelID == "other")
        #expect(await reopened.draft(documentID: documentID, providerID: key.providerID,
                                     modelID: key.modelID)?.edits[scanPageID]?.page == edited)
        let cached = try await reopened.usage()
        #expect(cached.pages == 1 && cached.bytes > 0)
        try await cache.clear()
        #expect(await reopened.page(for: key) == nil)
        #expect(await reopened.draft(documentID: documentID) == nil)
        await #expect(throws: CancellationError.self) { try await cache.save(page, for: key, generation: generation) }
    }

    @Test("矢量表格分栏、有可搜索的单元格，长行分页，离线回退保留扫描页")
    func tablePDF() throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let draft = AIRestoredPage(blocks: [
            .init(type: .h1, text: "Transit"),
            .init(type: .table, table: .init(header: ["Route", "Details"], rows: [
                ["A12", String(repeating: "A long route winds along the river. ", count: 50)], ["B34", "Harbor"]
            ]))
        ])
        let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let source = try #require(context.makeImage())
        let ranges = try ReflowPDFExporter.write(to: url, pageCount: 2) { index in
            let layout = index == 0 ? try ReflowLayout.restored(draft) : .imagePage(reason: "pending")
            return .init(image: source, layout: layout)
        }
        let pdf = try #require(PDFDocument(url: url))
        #expect(ranges[0].count > 1)
        #expect(ranges[1].count == 1)
        #expect(pdf.findString("Harbor", withOptions: []).count == 1)
        let left = try #require(pdf.findString("Route", withOptions: []).first)
        let right = try #require(pdf.findString("Details", withOptions: []).first)
        let sheet = try #require(pdf.page(at: 0))
        #expect(left.bounds(for: sheet).maxX < right.bounds(for: sheet).minX)
    }

    private func mockClient() -> VisionAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VisualFixtureProtocol.self]
        return VisionAPIClient(configuration: configuration)
    }
}

private final class VisualFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let url = request.url, let client else { throw URLError(.badURL) }
            let status = Int(url.pathComponents.dropFirst().first ?? "") ?? 200
            let payload: [String: Any]
            if status != 200 {
                payload = ["error": ["message": "image unsupported fixture credential echoed"]]
            } else if url.path == "/chat/v1/models", request.httpMethod == "GET" {
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key" else {
                    throw URLError(.userAuthenticationRequired)
                }
                payload = ["data": [["id": "vision-model"], ["id": "vision-model"]]]
            } else {
                payload = try response()
            }
            let data = try JSONSerialization.data(withJSONObject: payload)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: data)
            client.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private func response() throws -> [String: Any] {
        let data = request.httpBody ?? readStream()
        guard request.httpMethod == "POST", let data,
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["model"] as? String == "vision-model",
              let messages = body["messages"] as? [[String: Any]],
              let user = messages.last, user["role"] as? String == "user",
              let content = user["content"] as? [[String: Any]], content.count == 2,
              let prompt = content.last?["text"] as? String else { throw URLError(.cannotParseResponse) }

        let answer: String
        switch request.url?.path {
        case "/chat/v1/chat/completions":
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key",
                  messages.first?["role"] as? String == "system", body["max_tokens"] as? Int == 16_384,
                  content[0]["type"] as? String == "image_url",
                  let nested = content[0]["image_url"] as? [String: String],
                  let image = nested["url"], let comma = image.firstIndex(of: ","),
                  let bytes = Data(base64Encoded: String(image[image.index(after: comma)...])),
                  image.hasPrefix(prompt != "What color fills the image? Reply RED, GREEN, or BLUE." ? "data:image/jpeg;base64," : "data:image/png;base64,") else {
                throw URLError(.cannotParseResponse)
            }
            answer = try recognized(bytes, prompt: prompt)
            if prompt == "1: FIREANBLOOB" {
                return ["choices": [["message": ["content": [
                    ["type": "thinking", "thinking": "Private working"],
                    ["type": "text", "text": answer]
                ]], "finish_reason": "stop"]]]
            }
            return ["choices": [["message": ["reasoning_content": "Private working", "content": answer], "finish_reason": "stop"]]]
        case "/msg/v1/messages":
            let auth = prompt == "reference" ? "x-api-key" : "Authorization"
            let value = prompt == "reference" ? "fixture-key" : "Bearer fixture-key"
            guard request.value(forHTTPHeaderField: auth) == value,
                  request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01",
                  body["system"] as? String != nil, body["max_tokens"] as? Int == 16_384,
                  content[0]["type"] as? String == "image",
                  let image = content[0]["source"] as? [String: String], image["type"] == "base64",
                  image["media_type"] == (prompt == "reference" ? "image/jpeg" : "image/png"),
                  let data = image["data"], let bytes = Data(base64Encoded: data) else {
                throw URLError(.cannotParseResponse)
            }
            answer = try recognized(bytes, prompt: prompt)
            return ["content": [["type": "thinking", "thinking": "Private working"], ["type": "text", "text": answer]], "stop_reason": "end_turn"]
        default:
            throw URLError(.badURL)
        }
    }

    private func recognized(_ bytes: Data, prompt: String) throws -> String {
        if prompt == "1: FIREANBLOOB" {
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  max(image.width, image.height) == 1440 else { throw URLError(.cannotParseResponse) }
            return #"{"edits":[{"id":1,"text":"FIRE AND BLOOD"}]}"#
        }
        if prompt == "reference" {
            guard bytes == Data([0xff, 0xd8, 0xff, 0xd9]) else { throw URLError(.cannotParseResponse) }
            return "verified"
        }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 32, image.height == 32,
              let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = pixel.data else { throw URLError(.cannotParseResponse) }
        pixel.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgb = data.assumingMemoryBound(to: UInt8.self)
        return ["RED", "GREEN", "BLUE"][(0..<3).max { rgb[$0] < rgb[$1] } ?? 0]
    }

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
