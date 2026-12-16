import XCTest

final class AcceptanceTarget: NSObject {
    // 从测试 bundle（而非 XCTest Runner）取出与主应用共用的构建前缀。
    static func appID() throws -> String {
        let id = try XCTUnwrap(Bundle(for: AcceptanceTarget.self).bundleIdentifier)
        let suffix = ".acceptance-ui"
        guard id.hasSuffix(suffix), id.count > suffix.count else {
            throw NSError(domain: "SimAcceptance", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "请重新生成工程，并检查验收目标的 Bundle ID。"
            ])
        }
        return String(id.dropLast(suffix.count))
    }
}
