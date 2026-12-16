import ReplayKit
import SwiftUI
import UserNotifications

/// 滚动截长图教程 + 启动按钮（任务卡 M3-2）。
/// 原理：系统录屏的「直播」功能把画面逐帧交给我们的直播扩展，扩展边收边拼。
struct ScrollCaptureGuideView: View {
    @State private var reminderStatus: UNAuthorizationStatus?

    var body: some View {
        List {
#if targetEnvironment(simulator)
            ContentUnavailableView(
                "需要在 iPhone 上录制", systemImage: "record.circle",
                description: Text("在模拟器中可回到「长图」，选择「录屏转长图」。")
            )
#else
            Section {
                BroadcastPickerButton()
                    .frame(maxWidth: .infinity, minHeight: 60)
            } footer: {
                Text("点上面的按钮开始。开始后切到要截的 App，匀速往下滚动，然后点屏幕左上角的红色指示条结束。")
            }
            Section("也可以从控制中心开始") {
                Label("在控制中心添加「屏幕录制」", systemImage: "1.circle")
                Label("长按录制按钮，选择「\(Bundle.main.appDisplayName)」", systemImage: "2.circle")
                Label("滚动屏幕，结束后回到这里编辑", systemImage: "3.circle")
            }
            if reminderStatus == .notDetermined {
                Button("开启完成提醒") {
                    Task {
                        let center = UNUserNotificationCenter.current()
                        _ = try? await center.requestAuthorization(options: [.alert, .sound])
                        reminderStatus = await center.notificationSettings().authorizationStatus
                    }
                }
            }
            Text("录完可以回到「长图」打开待编辑任务。")
                .foregroundStyle(.secondary)
#endif
        }
        .navigationTitle("滚动截长图")
        .task { reminderStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
    }
}

/// 系统录屏选择器，预选我们的直播扩展。
private struct BroadcastPickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
        picker.preferredExtension = Bundle.main.object(forInfoDictionaryKey: "SSBroadcastExtensionBundleID") as? String
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ view: RPSystemBroadcastPickerView, context: Context) {}
}
