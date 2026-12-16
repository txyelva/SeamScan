import AppKit
import CaptureKit
import SwiftUI

struct PermissionsSettings: View {
    let center: PermissionCenter
    let hotkeys: HotkeyCenter
    let watcher: ScreenshotFolderWatcher
    @AppStorage("capture.showThumbnail") private var showThumbnail = true
    @State private var restartError = false
    @State private var status: ScreenRecordingStatus?
    @State private var checking = false

    var body: some View {
        Form {
            LabeledContent("屏幕录制", value: statusLabel)
            Text(PermissionCenter.screenRecordingExplanation)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("前往系统设置") { Task { await PermissionActions.openSettings(center) } }
                Button("重新检查") { Task { await refresh() } }
                    .disabled(checking)
                Button("重新打开应用") {
                    Task {
                        hotkeys.suspend()
                        do { try await PermissionActions.reopen() }
                        catch {
                            for action in HotkeyAction.allCases {
                                try? hotkeys.register(hotkeys.binding(for: action), for: action)
                            }
                            restartError = true
                        }
                    }
                }
            }
            if restartError { Text("请退出天衣无缝，再从 Finder 重新打开。") }
            Toggle("截图后显示浮动缩略图", isOn: $showThumbnail)
            Toggle("监听系统截图文件夹", isOn: Binding(get: { watcher.enabled }, set: watcher.setEnabled))
            if watcher.enabled {
                LabeledContent("系统截图文件夹") {
                    if let name = watcher.folderName { Text(name) }
                    Button("选择文件夹…") { Task { await watcher.chooseFolder() } }
                }
                if let status = watcher.status { Text(status).foregroundStyle(.secondary) }
            }
            LabeledContent("登录时打开", value: "计划支持")
        }
        .formStyle(.grouped)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private var statusLabel: String {
        switch status {
        case .authorized: "已授权"
        case .denied, .notDetermined: "未授权"
        case nil: "正在检查…"
        }
    }

    private func refresh() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        status = await center.recheck().screenRecording
    }
}
