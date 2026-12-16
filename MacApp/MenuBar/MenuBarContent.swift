import AppKit
import SwiftUI
import StitchKit

struct MenuBarContent: View {
    let appDelegate: AppDelegate
    @AppStorage("capture.frame") private var screenshotFrame = ScreenshotFrame.plain

    var body: some View {
        let watcher = appDelegate.capture.screenshotFolder
        if watcher.recent.count >= 2 {
            Button("拼接最近的 \(watcher.recent.count) 张截图", systemImage: "rectangle.stack") {
                appDelegate.openRecentScreenshots()
            }
            .disabled(watcher.preparing)
            Divider()
        }
        Button("打开工作台", systemImage: "macwindow") { appDelegate.openWorkbench() }
            .keyboardShortcut("o")
        Menu("截图外框 · \(screenshotFrame.title)", systemImage: "rectangle.inset.filled") {
            Picker("截图外框", selection: $screenshotFrame) {
                ForEach(ScreenshotFrame.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        }
        Divider()
        Button("区域/窗口截屏", systemImage: "viewfinder") { appDelegate.capture.start() }
        Button("截图上次区域") { appDelegate.capture.captureLastRegion() }
            .disabled(appDelegate.capture.preferences.lastRegion == nil)
        Button("延时全屏截图") { appDelegate.capture.captureDelayed() }
        Button("直接框选 OCR") { appDelegate.capture.startOCR() }
        Button("滚动截屏", systemImage: "rectangle.expand.vertical") { appDelegate.capture.startScrollCapture() }

        Divider()

        Button("从剪贴板贴图", systemImage: "pin") { appDelegate.capture.pinClipboard() }
        Button(appDelegate.capture.pins.state.isHidden ? "显示全部贴图" : "隐藏全部贴图") {
            appDelegate.capture.pins.toggleHidden()
        }
        .disabled(appDelegate.capture.pins.state.pins.isEmpty)
        Button("取消全部穿透") { appDelegate.capture.pins.clearClickThrough() }
            .disabled(!appDelegate.capture.pins.state.hasClickThrough)

        Divider()

        Button("偏好设置…") { appDelegate.openSettings() }
            .keyboardShortcut(",")
        Button("打开最后保存目录") { SaveLocationService.openLastFolder() }
            .disabled(!SaveLocationService.canOpenFolder)

        Divider()

        Button("退出天衣无缝") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
