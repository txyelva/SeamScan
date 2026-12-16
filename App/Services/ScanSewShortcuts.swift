import AppIntents

struct StitchRecentScreenshotsIntent: AppIntent {
    static let title: LocalizedStringResource = "拼接最近的截图"
    static let description = IntentDescription("从本机相册读取最近的截图，然后打开长图编辑器。")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "截图数量", default: 6, inclusiveRange: (2, 300))
    var count: Int

    @Dependency private var environment: AppEnvironment

    @MainActor
    func perform() async throws -> some IntentResult {
        let ids = try await environment.photos.recentScreenshotIDs(limit: count)
        environment.router.openScreenCaptures(ids)
        return .result()
    }
}

struct ScanDocumentIntent: AppIntent {
    static let title: LocalizedStringResource = "扫描文档"
    static let description = IntentDescription("打开文档扫描相机。")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Dependency private var environment: AppEnvironment

    @MainActor
    func perform() async throws -> some IntentResult {
        environment.router.openCamera()
        return .result()
    }
}

struct ScanSewShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StitchRecentScreenshotsIntent(),
            phrases: ["用\(.applicationName)拼接最近的截图"],
            shortTitle: "拼接截图",
            systemImageName: "rectangle.stack"
        )
        AppShortcut(
            intent: ScanDocumentIntent(),
            phrases: ["用\(.applicationName)扫描文档"],
            shortTitle: "扫描文档",
            systemImageName: "doc.viewfinder"
        )
    }
}
