import Foundation

/// 主 App 与扩展（直播扩展、分享扩展）共享的存储位置。
///
/// App Group 标识由构建设置 `SS_APP_GROUP` 写进各 target 的 Info.plist（键 `SSAppGroupIdentifier`），
/// 这样换签名团队或 Bundle ID 前缀时只需要改 xcconfig，不用改代码。
public enum AppGroup {
    public static let infoPlistKey = "SSAppGroupIdentifier"

    public static var identifier: String? {
        Bundle.main.object(forInfoDictionaryKey: infoPlistKey) as? String
    }

    public static var sharedContainerURL: URL? {
        guard let identifier else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// Mac 优先使用应用支持目录；iOS 未获得共享容器时继续使用临时目录。
    public static var containerURL: URL {
        if let sharedContainerURL { return sharedContainerURL }
        #if os(macOS)
        return macFallbackContainerURL(bundleIdentifier: Bundle.main.bundleIdentifier)
        #else
        return FileManager.default.temporaryDirectory.appending(path: "ScanSewFallbackContainer", directoryHint: .isDirectory)
        #endif
    }

    #if os(macOS)
    static func macFallbackContainerURL(bundleIdentifier: String?) -> URL {
        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = support.appending(path: bundleIdentifier ?? "ScanSew", directoryHint: .isDirectory)
        // Keep the URL API nonthrowing. url(for:) surfaces directory creation errors to callers.
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    #endif

    /// 约定的子目录。新增目录请加在这里，不要在各处拼字符串。
    public enum Directory: String, CaseIterable, Sendable {
        /// 扫描文档的页面图片：Scans/<documentID>/<pageID>-original.jpg / -processed.jpg
        case scans = "Scans"
        /// 分享扩展、直播扩展交给主 App 处理的待办：Inbox/<jobID>/...
        case inbox = "Inbox"
        /// 导出的临时文件，可随时清理（App 每次启动时在后台清掉启动前留下的，见 `LaunchCleanup`）
        case exports = "Exports"
    }

    public static func url(for directory: Directory) throws -> URL {
        let url = containerURL.appending(path: directory.rawValue, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
