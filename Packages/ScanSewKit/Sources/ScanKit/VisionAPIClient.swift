import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum VisionAPIError: LocalizedError, Sendable, Equatable {
    case invalidEndpoint, missingKey, unauthorized, rateLimit, invalidImage, unsupportedImage
    case endpointMismatch, rejected(Int), transport, invalidResponse, incompleteResponse, testFailed

    public var stopsRestoration: Bool {
        switch self {
        case .invalidEndpoint, .missingKey, .unauthorized, .endpointMismatch, .unsupportedImage: true
        default: false
        }
    }

    public var canRetryRestoration: Bool { self == .rateLimit || self == .transport }

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "请填写不含账号、参数和片段的 HTTPS Base URL。"
        case .missingKey: "请先在供应商设置保存 API Key。"
        case .unauthorized: "鉴权失败（401 / 403）。请核对密钥及套餐端点。"
        case .rateLimit: "请求受限（429）。请检查剩余额度或稍后重试。"
        case .invalidImage: "无法编码页面图片。请检查扫描页是否可读。"
        case .unsupportedImage: "接口拒绝图片输入，请更换支持识图的模型。"
        case .endpointMismatch: "接口地址不匹配。请核对协议、模型 ID 及按量或套餐地址。"
        case let .rejected(status): "供应商拒绝请求（HTTP \(status)）。请核对模型和套餐权限。"
        case .transport: "无法连接供应商。请检查网络和 Base URL。"
        case .invalidResponse: "供应商返回的内容无法读取。请核对协议和模型。"
        case .incompleteResponse: "模型输出未完成。可重试该页或更换模型。"
        case .testFailed: "模型未能读出合成图中的颜色。请核对模型是否支持识图。"
        }
    }
}

public struct VisionAPIClient: Sendable {
    /// Reasoning models such as Kimi k3 spend part of the budget on hidden thinking before
    /// emitting a full HTML page. 4096 truncated real pages in Build 16.
    public static let maxOutputTokens = 16_384

    // 多个客户端副本共享会话，最后一个释放时解除会话对代理的持有。
    private final class Transport: Sendable {
        let session: URLSession

        init(configuration: URLSessionConfiguration) {
            session = URLSession(configuration: configuration, delegate: DirectEndpoint(), delegateQueue: nil)
        }

        deinit { session.finishTasksAndInvalidate() }
    }

    private let transport: Transport
    #if DEBUG && os(macOS)
    private var mockResponse: (@Sendable (URLRequest) throws -> (Data, HTTPURLResponse))?

    /// Replaces all HTTP transport for the local Mac acceptance fixture.
    public init(mockResponse: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) {
        self.init(configuration: .ephemeral)
        self.mockResponse = mockResponse
    }
    #endif

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        let configuration = configuration.copy() as! URLSessionConfiguration
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 300
        transport = Transport(configuration: configuration)
    }

    public func models(provider: VisionProvider, key: String) async throws -> [String] {
        guard provider.api == .openAI else { throw VisionAPIError.endpointMismatch }
        let data = try await send(try request(provider, key: key, models: true), image: false)
        struct List: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { throw VisionAPIError.invalidResponse }
        return Set(list.data.map(\.id).filter { !$0.isEmpty }).sorted()
    }

    public func complete(provider: VisionProvider, model: String, key: String, instruction: String,
                         prompt: String, image: Data, mimeType: String = "image/jpeg") async throws -> String {
        var request = try request(provider, key: key)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoded = image.base64EncodedString()
        let text = ["type": "text", "text": prompt]
        let body: [String: Any]
        switch provider.api {
        case .openAI:
            let attachment: [String: Any] = ["type": "image_url", "image_url": ["url": "data:\(mimeType);base64,\(encoded)"]]
            body = ["model": model, "max_tokens": Self.maxOutputTokens, "messages": [
                ["role": "system", "content": instruction],
                ["role": "user", "content": [attachment, text]]
            ]]
        case .anthropic:
            let attachment: [String: Any] = ["type": "image", "source": [
                "type": "base64", "media_type": mimeType, "data": encoded
            ]]
            body = ["model": model, "system": instruction, "max_tokens": Self.maxOutputTokens,
                    "messages": [["role": "user", "content": [attachment, text]]]]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(request, image: true)
        let result: String?
        switch provider.api {
        case .openAI:
            let response = try? JSONDecoder().decode(ChatResponse.self, from: data)
            let choice = response?.choices.first
            if let reason = choice?.finish_reason, reason != "stop" { throw VisionAPIError.incompleteResponse }
            result = choice?.message.finalText
        case .anthropic:
            let response = try? JSONDecoder().decode(MessagesResponse.self, from: data)
            if let reason = response?.stop_reason, reason != "end_turn", reason != "stop_sequence" {
                throw VisionAPIError.incompleteResponse
            }
            result = response.map { Self.finalText(in: $0.content) }
        }
        guard let result, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VisionAPIError.invalidResponse
        }
        return result
    }

    @concurrent
    public func test(provider: VisionProvider, model: String, key: String) async throws -> Duration {
        let colors: [(name: String, rgb: (CGFloat, CGFloat, CGFloat))] = [
            ("RED", (0.85, 0.01, 0.01)), ("GREEN", (0.01, 0.72, 0.01)), ("BLUE", (0.01, 0.01, 0.85))
        ]
        let color = colors.randomElement()!
        guard let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw VisionAPIError.invalidImage
        }
        context.setFillColor(red: color.rgb.0, green: color.rgb.1, blue: color.rgb.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        guard let image = context.makeImage() else { throw VisionAPIError.invalidImage }
        let encoded = try Self.encode(image, type: .png)
        let start = ContinuousClock.now
        let answer = try await complete(provider: provider, model: model, key: key,
                                        instruction: "Read the attached image and answer with one word.",
                                        prompt: "What color fills the image? Reply RED, GREEN, or BLUE.",
                                        image: encoded, mimeType: "image/png")
        let token = answer.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        guard token.uppercased() == color.name else { throw VisionAPIError.testFailed }
        return start.duration(to: .now)
    }

    static func encode(_ image: CGImage, type: UTType, quality: Double = 0.87) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw VisionAPIError.invalidImage
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw VisionAPIError.invalidImage }
        return data as Data
    }

    private func request(_ provider: VisionProvider, key: String, models: Bool = false) throws -> URLRequest {
        guard !key.isEmpty, key.rangeOfCharacter(from: .controlCharacters) == nil else { throw VisionAPIError.missingKey }
        var request = URLRequest(url: try provider.endpoint(models: models))
        if provider.api == .anthropic {
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            if !provider.bearerForAnthropic {
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                return request
            }
        }
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func send(_ request: URLRequest, image: Bool) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            #if DEBUG && os(macOS)
            if let mockResponse {
                (data, response) = try mockResponse(request)
            } else {
                (data, response) = try await transport.session.data(for: request)
            }
            #else
            (data, response) = try await transport.session.data(for: request)
            #endif
        } catch {
            try Task.checkCancellation()
            throw VisionAPIError.transport
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw VisionAPIError.invalidResponse }
        switch http.statusCode {
        case 200..<300: return data
        case 401, 403: throw VisionAPIError.unauthorized
        case 429: throw VisionAPIError.rateLimit
        case 300..<400, 404, 405: throw VisionAPIError.endpointMismatch
        default:
            // Inspect diagnostic text only for classification. It may echo credentials or page data.
            if image, [400, 415, 422].contains(http.statusCode),
               let message = String(data: data.prefix(4096), encoding: .utf8)?.lowercased(),
               message.contains("image") || message.contains("vision") || message.contains("图片") {
                throw VisionAPIError.unsupportedImage
            }
            throw VisionAPIError.rejected(http.statusCode)
        }
    }

    private struct ContentBlock: Decodable {
        let type: String
        let text: String?
    }

    private static func finalText(in blocks: [ContentBlock]) -> String {
        blocks.filter { $0.type == "text" || $0.type == "output_text" }
            .compactMap(\.text).joined(separator: "\n")
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let finalText: String?
                private enum CodingKeys: String, CodingKey { case content }

                init(from decoder: Decoder) throws {
                    let fields = try decoder.container(keyedBy: CodingKeys.self)
                    // reasoning_content is separate from the final answer.
                    finalText = (try? fields.decode(String.self, forKey: .content)) ??
                        (try? fields.decode([ContentBlock].self, forKey: .content)).map { VisionAPIClient.finalText(in: $0) }
                }
            }
            let message: Message
            let finish_reason: String?
        }
        let choices: [Choice]
    }

    private struct MessagesResponse: Decodable {
        let content: [ContentBlock]
        let stop_reason: String?
    }

    private final class DirectEndpoint: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
