import Foundation
import ScanKit
import ScanSewAppCore

enum MacAISettingsModel {
    static func message(_ error: Error) -> String {
        if case AIKeychainError.missingEntitlement = error {
            return "此 Mac 版本缺少匹配的 Mac Development 描述文件（−34018）。请配置该描述文件并重新签名，以启用数据保护钥匙串。密钥更改未保存。"
        }
        return error.localizedDescription
    }

    static func models(_ ids: [String], existing: [VisionModel]) -> [VisionModel] {
        var seen = Set<String>()
        return ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .map { id in existing.first { $0.id == id } ?? VisionModel(id: id) }
    }
}
