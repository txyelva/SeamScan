import AppIntents
import LibraryKit
import SharedKit
import SwiftUI
import UserNotifications

@main
struct ScanSewApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(ScanSewNotifications.self) private var notifications
    @State private var environment: AppEnvironment

    init() {
        #if DEBUG
        let environment = AIRestoreAcceptance.environment() ?? AppEnvironment.live()
        #else
        let environment = AppEnvironment.live()
        #endif
        _environment = State(initialValue: environment)
        AppDependencyManager.shared.add(dependency: environment)
        // 上次被系统杀掉时留下的导出临时文件和扩展草稿：后台低优先级清理，不拖慢启动，失败只记日志
        let launchedAt = Date.now
        Task.detached(priority: .background) { LaunchCleanup.run(launchedAt: launchedAt) }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(environment)
                .modelContainer(environment.library.container)
                .task {
                    notifications.router = environment.router
                    #if DEBUG
                    await AIRestoreAcceptance.seed(environment.library)
                    #endif
                }
                #if DEBUG
                .preferredColorScheme(AIRestoreAcceptance.appearance)
                #endif
                .onChange(of: scenePhase, initial: true) {
                    environment.ocr.setForegroundActive(scenePhase == .active)
                }
                .onOpenURL { environment.router.handle($0) }
        }
    }
}

@MainActor
final class ScanSewNotifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var router: AppRouter? {
        didSet {
            if let opening, let router {
                router.handle(opening)
                self.opening = nil
            }
        }
    }

    private var opening: URL?

    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let raw = response.notification.request.content.userInfo["url"] as? String,
              let url = URL(string: raw), url.scheme == AppLinks.scheme, url.host() == "stitch"
        else { return }
        await open(url)
    }

    private func open(_ url: URL) {
        if let router { router.handle(url) }
        else { opening = url }
    }
}
