import Foundation

public enum VisionAPI: String, Codable, CaseIterable, Sendable {
    case openAI, anthropic
}

public enum VisionProviderGroup: String, Codable, CaseIterable, Sendable {
    case plan = "Coding Plan / 套餐包月"
    case metered = "标准按量 API"
    case custom = "自定义兼容端点"
}

public struct VisionModel: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var visible: Bool
    public var supportsVision: Bool

    /// New models are usable right away. Only a runtime refusal (unsupported image) turns vision off.
    public init(id: String, visible: Bool = true, supportsVision: Bool = true) {
        self.id = id
        self.visible = visible
        self.supportsVision = supportsVision
    }
}

/// Public settings only. A credential is looked up separately using the provider UUID.
public struct VisionProvider: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public let group: VisionProviderGroup
    public var api: VisionAPI
    public var baseURL: String
    public var alternateURL: String?
    public var bearerForAnthropic = false
    public var models: [VisionModel]

    public init(name: String, group: VisionProviderGroup, api: VisionAPI = .openAI,
                baseURL: String, alternateURL: String? = nil, models: [VisionModel] = []) {
        self.name = name
        self.group = group
        self.api = api
        self.baseURL = baseURL
        self.alternateURL = alternateURL
        self.models = models
    }

    public mutating func selectAPI(_ newValue: VisionAPI) {
        guard api != newValue else { return }
        let oldURL = baseURL
        baseURL = alternateURL ?? ""
        alternateURL = oldURL
        api = newValue
    }

    public func endpoint(models: Bool = false) throws -> URL {
        guard var parts = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw VisionAPIError.invalidEndpoint
        }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if api == .anthropic {
            if !path.hasSuffix("/v1") { path += "/v1" }
            path += "/messages"
        } else {
            path += models ? "/models" : "/chat/completions"
        }
        parts.percentEncodedPath = path
        guard let url = parts.url else { throw VisionAPIError.invalidEndpoint }
        return url
    }

    /// Recommended image-capable IDs for plan endpoints.
    public var suggestedVisionModelIDs: [String] {
        guard group == .plan else { return [] }
        let endpoint = URLComponents(string: baseURL)?.host
        switch endpoint {
        case "ark.cn-beijing.volces.com": return ["doubao-seed-2.1-pro", "doubao-seed-2.1-lite"]

        case "api.kimi.com", "api.kimi.ai": return ["kimi-for-coding"]
        case "coding.dashscope.aliyuncs.com": return ["qwen3.7-plus", "qwen3.6-plus", "kimi-k2.5"]
        case "token-plan.cn-beijing.maas.aliyuncs.com": return ["qwen3.8-max", "qwen3.7-plus"]
        default:
            if alternateURL?.contains("token-plan.cn-beijing.maas.aliyuncs.com") == true {
                return ["qwen3.8-max", "qwen3.7-plus"]
            }
            return []
        }
    }

    public static let presets: [VisionProvider] = [
        .init(name: "火山方舟 Coding Plan", group: .plan,
              baseURL: "https://ark.cn-beijing.volces.com/api/coding/v3", alternateURL: "https://ark.cn-beijing.volces.com/api/coding"),
        .init(name: "火山方舟 Agent Plan", group: .plan,
              baseURL: "https://ark.cn-beijing.volces.com/api/plan/v3", alternateURL: "https://ark.cn-beijing.volces.com/api/plan"),
        .init(name: "Kimi Code 编程计划", group: .plan,
              baseURL: "https://api.kimi.com/coding/v1", alternateURL: "https://api.kimi.com/coding"),
        .init(name: "智谱 GLM Coding Plan · 中国大陆", group: .plan,
              baseURL: "https://open.bigmodel.cn/api/coding/paas/v4", alternateURL: "https://open.bigmodel.cn/api/anthropic"),
        .init(name: "智谱 GLM Coding Plan · 国际", group: .plan,
              baseURL: "https://api.z.ai/api/coding/paas/v4"),
        .init(name: "阿里云百炼 Coding Plan", group: .plan,
              baseURL: "https://coding.dashscope.aliyuncs.com/v1", alternateURL: "https://coding.dashscope.aliyuncs.com/apps/anthropic"),
        .init(name: "阿里云百炼 Token Plan", group: .plan,
              baseURL: "https://token-plan.cn-beijing.maas.aliyuncs.com/compatible-mode/v1",
              alternateURL: "https://token-plan.cn-beijing.maas.aliyuncs.com/apps/anthropic"),
        .init(name: "腾讯云 Coding Plan", group: .plan,
              baseURL: "https://api.lkeap.cloud.tencent.com/coding/v3", alternateURL: "https://api.lkeap.cloud.tencent.com/coding/anthropic"),
        .init(name: "小米 MiMo Token Plan", group: .plan,
              baseURL: "https://token-plan-cn.xiaomimimo.com/v1", alternateURL: "https://token-plan-cn.xiaomimimo.com/anthropic"),
        .init(name: "火山方舟 API", group: .metered,
              baseURL: "https://ark.cn-beijing.volces.com/api/v3",
              models: ["doubao-seed-2-1-pro-260915", "doubao-seed-2-1-lite-260915"].map { .init(id: $0, supportsVision: true) }),
        .init(name: "Kimi · 中国大陆", group: .metered, baseURL: "https://api.moonshot.cn/v1"),
        .init(name: "Kimi · 国际", group: .metered, baseURL: "https://api.moonshot.ai/v1"),
        .init(name: "MiniMax · 中国大陆", group: .metered, baseURL: "https://api.minimaxi.com/v1"),
        .init(name: "MiniMax · 国际", group: .metered, baseURL: "https://api.minimax.io/v1"),
        .init(name: "OpenAI API", group: .metered, baseURL: "https://api.openai.com/v1"),
        .init(name: "Anthropic Claude API", group: .metered, api: .anthropic, baseURL: "https://api.anthropic.com"),
        .init(name: "Google Gemini API", group: .metered, baseURL: "https://generativelanguage.googleapis.com/v1beta/openai"),
        .init(name: "阿里云百炼 Model Studio · 中国大陆", group: .metered, baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1"),
        .init(name: "阿里云百炼 Model Studio · 国际", group: .metered, baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"),
        .init(name: "智谱 GLM · 中国大陆", group: .metered, baseURL: "https://open.bigmodel.cn/api/paas/v4"),
        .init(name: "硅基流动", group: .metered, baseURL: "https://api.siliconflow.cn/v1"),
        .init(name: "OpenRouter", group: .metered, baseURL: "https://openrouter.ai/api/v1"),
        .init(name: "自定义 OpenAI 兼容", group: .custom, baseURL: ""),
        .init(name: "自定义 Anthropic 兼容", group: .custom, api: .anthropic, baseURL: ""),
    ]
}
