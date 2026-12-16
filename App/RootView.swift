import SwiftUI

struct RootView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var router = environment.router
        TabView(selection: $router.selectedTab) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    NavigationStack { page(for: tab) }
                }
                // Pending jobs live as a pinned card on 长图; the badge points there from other tabs.
                .badge(tab == .stitch ? environment.inbox.jobs.count : 0)
            }
        }
        .tint(SilkTheme.accent)
        #if DEBUG
        .task {
            // 模拟器验收：演示相机 / 审片裁边从扫描页启动
            if CameraDemo.isEnabled, CameraDemo.opensCameraOnLaunch || CameraDemo.opensReviewCrop || CameraDemo.opensPolishReview {
                environment.router.selectedTab = .scan
            }
        }
        #endif
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            environment.inbox.refresh()
        }
    }
}

extension RootView {
    @ViewBuilder
    private func page(for tab: AppTab) -> some View {
        switch tab {
        case .stitch: StitchHomeView()
        case .scan: ScanHomeView()
        case .library: LibraryView()
        case .settings: SettingsView()
        }
    }
}

#Preview {
    RootView()
        .environment(AppEnvironment.preview())
        .modelContainer(AppEnvironment.preview().library.container)
}
