import Foundation
import Observation
import ScanKit
import Security

public struct AIKeychain {
    private let service: String

    // 使用当前应用的标识。原发行包沿用原标识时仍能读到旧密钥。
    public init(service: String = (Bundle.main.bundleIdentifier ?? "org.example.seamscan") + ".ai-provider") {
        self.service = service
    }

    public func read(_ id: UUID) throws -> String? {
        var query = identity(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else { throw AIKeychainError(status: status) }
        return key
    }

    public func write(_ key: String, for id: UUID) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let query = identity(id)
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw AIKeychainError(status: updated) }
        let added = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        guard added == errSecSuccess else { throw AIKeychainError(status: added) }
    }

    public func remove(_ id: UUID) throws {
        let status = SecItemDelete(identity(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AIKeychainError(status: status) }
    }

    public static func masked(_ key: String?) -> String {
        guard let key, !key.isEmpty else { return "未配置" }
        return key.count > 4 ? "已配置 · ••••" + String(key.suffix(4)) : "已配置 · ••••"
    }

    private func identity(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString, kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }
}

public enum AIKeychainError: LocalizedError {
    case unavailable, missingEntitlement

    init(status: OSStatus) {
        self = status == errSecMissingEntitlement ? .missingEntitlement : .unavailable
    }

    public var errorDescription: String? {
        switch self {
        case .unavailable: "无法访问本机钥匙串。请解锁设备后重试。"
        case .missingEntitlement: "这个版本缺少钥匙串权限，请安装正式签名的版本。"
        }
    }
}

@Observable
public final class AIProviderStore {
    public private(set) var providers: [VisionProvider]
    public private(set) var keyLabels: [UUID: String] = [:]
    public private(set) var cacheRevision = UUID()
    public let client: VisionAPIClient
    public let cache: AIRestoreCache
    private let defaults: UserDefaults
    private let keychain: AIKeychain
    private let settingsKey = "ai.vision.providers"
    /// Build 17 opens every saved model; later only a runtime refusal hides one.
    public static let openModelsMigrationKey = "ai.vision.migration.build17-open-models"

    public init(defaults: UserDefaults = .standard, keychain: AIKeychain = AIKeychain(),
         client: VisionAPIClient = VisionAPIClient(), cache: AIRestoreCache = AIRestoreCache(
            root: URL.applicationSupportDirectory.appending(path: "AI-Restoration", directoryHint: .isDirectory)
         )) {
        self.defaults = defaults
        self.keychain = keychain
        self.client = client
        self.cache = cache
        let stored = defaults.data(forKey: settingsKey)
            .flatMap { try? JSONDecoder().decode([VisionProvider].self, from: $0) } ?? []
        // 旧配置含重复标识时与 save 的首次匹配规则保持一致，避免生成重复字典键。
        var seen = Set<UUID>()
        providers = stored.filter { seen.insert($0.id).inserted }
        if !defaults.bool(forKey: Self.openModelsMigrationKey) {
            providers = providers.map { provider in
                var opened = provider
                opened.models = provider.models.map { VisionModel(id: $0.id, visible: true, supportsVision: true) }
                return opened
            }
            if let encoded = try? JSONEncoder().encode(providers) { defaults.set(encoded, forKey: settingsKey) }
            defaults.set(true, forKey: Self.openModelsMigrationKey)
        }
        refreshCredentials()
    }

    #if DEBUG && os(macOS)
    private var mockProviderID: UUID?

    /// This fixture uses the local client transport and has no stored credential.
    public func installMacPreviewProvider(_ provider: VisionProvider) {
        mockProviderID = provider.id
        providers = [provider]
        keyLabels = [provider.id: "Mock · 本机验收"]
    }
    #endif

    /// Visible, image-capable models of providers that have a key.
    public var selectableProviders: [VisionProvider] {
        providers.filter { provider in
            keyLabels[provider.id] != nil && provider.models.contains { $0.visible && $0.supportsVision }
        }
    }

    /// A model refused image input at runtime. Keep it listed but remove it from image choices.
    public func markVisionUnsupported(providerID: UUID, modelID: String) {
        guard var provider = providers.first(where: { $0.id == providerID }),
              let index = provider.models.firstIndex(where: { $0.id == modelID }),
              provider.models[index].supportsVision else { return }
        provider.models[index].supportsVision = false
        try? save(provider, key: nil, removeKey: false)
    }

    public func refreshCredentials() {
        keyLabels = Dictionary(uniqueKeysWithValues: providers.compactMap { provider in
            #if DEBUG && os(macOS)
            if provider.id == mockProviderID { return (provider.id, "Mock · 本机验收") }
            #endif
            guard let key = try? keychain.read(provider.id) else { return nil }
            return (provider.id, AIKeychain.masked(key))
        })
    }

    public func key(for providerID: UUID) throws -> String {
        #if DEBUG && os(macOS)
        if providerID == mockProviderID { return "mac-preview-fixture" }
        #endif
        guard let key = try keychain.read(providerID), !key.isEmpty else { throw VisionAPIError.missingKey }
        return key
    }

    public func save(_ provider: VisionProvider, key: String?, removeKey: Bool) throws {
        _ = try provider.endpoint()
        var updated = providers
        if let index = updated.firstIndex(where: { $0.id == provider.id }) { updated[index] = provider }
        else { updated.append(provider) }
        let encoded = try JSONEncoder().encode(updated)
        if let key, !key.isEmpty { try keychain.write(key, for: provider.id) }
        else if removeKey { try keychain.remove(provider.id) }
        defaults.set(encoded, forKey: settingsKey)
        providers = updated
        refreshCredentials()
    }

    public func remove(_ provider: VisionProvider) throws {
        let updated = providers.filter { $0.id != provider.id }
        let encoded = try JSONEncoder().encode(updated)
        try keychain.remove(provider.id)
        defaults.set(encoded, forKey: settingsKey)
        providers = updated
        refreshCredentials()
    }

    public func clearCache() async throws {
        try await cache.clear()
        cacheRevision = UUID()
    }
}
