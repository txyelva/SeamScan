import AppKit
import CaptureKit
import ScreenCaptureKit
import SwiftUI

struct MacPermissionChecker: PermissionChecking {
    func preflightScreenRecording() -> Bool { CGPreflightScreenCaptureAccess() }
    func canReadShareableContent() async -> Bool {
        (try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)) != nil
    }
    func requestScreenRecording() { _ = CGRequestScreenCaptureAccess() }
    func checkFolderBookmark() -> FolderBookmarkStatus { SaveLocationService.status }
}

enum PermissionActions {
    static func openSettings(_ center: PermissionCenter) async {
        if await center.recheck().screenRecording == .notDetermined {
            await center.requestScreenRecording()
        }
        NSWorkspace.shared.open(PermissionCenter.screenRecordingSettingsURL)
    }

    static func reopen() async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.arguments = ["--open-preferences"]
        _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
        NSApp.terminate(nil)
    }
}

struct PermissionCard: View {
    let center: PermissionCenter
    let hotkeys: HotkeyCenter
    let authorized: () -> Void
    @State private var message = ""
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("允许屏幕录制", systemImage: "lock.shield").font(.title2)
            Text(PermissionCenter.screenRecordingExplanation).fixedSize(horizontal: false, vertical: true)
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            HStack {
                Button("重新打开应用") {
                    Task {
                        hotkeys.suspend()
                        do { try await PermissionActions.reopen() }
                        catch {
                            for action in HotkeyAction.allCases {
                                try? hotkeys.register(hotkeys.binding(for: action), for: action)
                            }
                            message = "请退出天衣无缝，再从 Finder 重新打开。"
                        }
                    }
                }
                Spacer()
                Button("重新检查") {
                    checking = true
                    Task {
                        defer { checking = false }
                        if await center.recheck().screenRecording == .authorized { authorized() }
                        else { message = "还未获得权限。请在系统设置中允许屏幕录制后再试。" }
                    }
                }
                .disabled(checking)
                Button("前往系统设置") { Task { await PermissionActions.openSettings(center) } }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}
