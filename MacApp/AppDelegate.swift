import AppKit
import ScanSewAppCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let capture = CaptureCoordinator()
    private let stitchRoute = WorkbenchStitchRoute()
    private let environment = MacEnvironment()
    private var workbench: NSWindowController?
    private var settings: NSWindowController?
    private var permission: NSWindowController?

    private var ordinaryWindows: [NSWindow] {
        [workbench?.window, settings?.window, permission?.window, capture.editor].compactMap { $0 }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--workbench-dark-appearance") {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        #endif
        #if DEBUG
        if MacM3Fixture.enabled {
            openWorkbench()
            if ProcessInfo.processInfo.arguments.contains("--open-preferences") { openSettings() }
            return
        }
        #endif
        capture.onPermissionNeeded = { [weak self] in self?.openPermission() }
        capture.onPresentEditor = { [weak self] window in
            window.delegate = self
            self?.bringForward(window)
        }
        capture.installHotkey()
        capture.screenshotFolder.restore()
        capture.onPresentStitch = { [weak self] preview, message in
            self?.openStitch(preview, message: message)
        }
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "mac.didOpenWorkbench") {
            defaults.set(true, forKey: "mac.didOpenWorkbench")
            openWorkbench()
        }
        if !CGPreflightScreenCaptureAccess() {
            openPermission()
        } else if ProcessInfo.processInfo.arguments.contains("--open-preferences") {
            openSettings()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let visible = ordinaryWindows.filter(\.isVisible)
        if visible.isEmpty { openWorkbench() }
        else { visible.forEach(bringForward) }
        return false
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        capture.screenParametersChanged()
    }

    func openRecentScreenshots() {
        Task {
            do {
                if let (preview, originals) = try await capture.screenshotFolder.prepare() {
                    openStitch(preview, originals: originals)
                }
            } catch {
                capture.screenshotFolder.status = "无法读取最近的截图。"
            }
        }
    }

    private func openStitch(_ preview: StitchRecentPreview, message: String? = nil,
                            originals: [ScreenshotFolderWatcher.Entry] = []) {
        let model = StitchEditorModel(input: .prepared(preview), automaticPreview: false)
        model.notice = message
        stitchRoute.request = .init(model: model, originals: originals)
        openWorkbench()
    }

    func openWorkbench() {
        if workbench == nil {
            workbench = makeWindowController("工作台", root: WorkbenchView(capture: capture, route: stitchRoute).environment(environment),
                                             size: NSSize(width: 900, height: 600))
            workbench?.window?.contentMinSize = NSSize(width: 820, height: 480)
        }
        if let window = workbench?.window { bringForward(window) }
    }

    func openSettings() {
        if settings == nil {
            settings = makeWindowController("偏好设置", root: SettingsScene(capture: capture).environment(environment),
                                            size: NSSize(width: 740, height: 580))
        }
        if let window = settings?.window { bringForward(window) }
    }

    private func openPermission() {
        if permission == nil {
            permission = makeWindowController("屏幕录制", root: PermissionCard(center: capture.permissions,
                hotkeys: capture.hotkeys) { [weak self] in
                    self?.permission?.window?.close()
                    self?.capture.retryAfterScreenPermission()
                }, size: nil)
        }
        if let window = permission?.window { bringForward(window) }
    }

    private func makeWindowController(_ title: String, root: some View, size: NSSize?) -> NSWindowController {
        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        if let size {
            window.styleMask.insert(.resizable)
            window.setContentSize(size)
            window.contentMinSize = NSSize(width: 570, height: 420)
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return NSWindowController(window: window)
    }

    private func bringForward(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            if ordinaryWindows.allSatisfy({ !$0.isVisible && !$0.isMiniaturized }) {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
