import AppKit
import CaptureKit
import SwiftUI
import StitchKit

struct SettingsScene: View {
    let capture: CaptureCoordinator
    @AppStorage("capture.frame") private var screenshotFrame = ScreenshotFrame.plain

    private enum Page: String, CaseIterable, Identifiable {
        case capture = "截图", markup = "标注", pin = "贴图", ocr = "OCR", general = "通用与权限", ai = "AI"
        var id: Self { self }
        var icon: String {
            switch self {
            case .capture: "viewfinder"
            case .markup: "pencil.tip"
            case .pin: "pin"
            case .ocr: "text.viewfinder"
            case .general: "lock.shield"
            case .ai: "sparkles"
            }
        }
    }

    @State private var page: Page? = {
        #if DEBUG
        if MacM3Fixture.enabled { return .ai }
        #endif
        return .capture
    }()
    @State private var shadowColor = Color.black
    @AppStorage("capture.crosshair") private var crosshair = true
    @AppStorage("capture.cursor") private var cursor = false
    @AppStorage("capture.corner") private var corner = 0.0
    @AppStorage("capture.shadow") private var shadow = false
    @AppStorage("capture.shadowRadius") private var shadowRadius = 12.0
    @AppStorage("capture.srgb") private var srgb = true
    @AppStorage("capture.copyOnSave") private var copyOnSave = true
    @AppStorage("capture.sound") private var sound = false
    @AppStorage("capture.doubleClick") private var doubleClick = CapturePreferences.DoubleClick.copy
    @AppStorage("capture.format") private var format = CapturePreferences.Format.png
    @AppStorage("capture.jpgQuality") private var jpgQuality = 0.9
    @AppStorage("capture.delay") private var delay = 3
    @AppStorage("capture.pinDoubleClick") private var pinDoubleClick = CapturePreferences.PinDoubleClick.collapse
    @AppStorage("capture.pinCorner") private var pinCorner = 8.0
    @AppStorage("capture.pinOpacity") private var pinOpacity = 1.0
    @AppStorage("capture.pinSingleSpace") private var pinSingleSpace = false
    @AppStorage("capture.markupTPins") private var markupTPins = false
    @AppStorage("capture.ocrMerge") private var ocrMerge = false
    @AppStorage("capture.ocrCopyOnly") private var ocrCopyOnly = false

    var body: some View {
        HSplitView {
            List(Page.allCases, selection: $page) { item in
                Label(item.rawValue, systemImage: item.icon)
                    .font(.body.weight(.medium)).frame(minHeight: 32).tag(item)
            }
            .listStyle(.sidebar)
            .frame(minWidth: 145, idealWidth: 164, maxWidth: 200)

            VStack(alignment: .leading, spacing: 0) {
                let current = page ?? .capture
                HStack(spacing: SilkTheme.gap) {
                    Image(systemName: current.icon)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(SilkTheme.accent)
                        .frame(width: 36, height: 36)
                        .background(SilkTheme.tintWash, in: .rect(cornerRadius: SilkTheme.smallRadius))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(current == .ai ? "AI 模型与供应商" : current.rawValue)
                            .font(.title2.weight(.semibold)).foregroundStyle(SilkTheme.ink)
                        if current == .ai {
                            Text("密钥仅存于本机钥匙串。还原前会先确认发送范围。")
                                .font(.callout).foregroundStyle(SilkTheme.secondary)
                        }
                    }
                }
                .padding(.horizontal, SilkTheme.gutter)
                .padding(.vertical, 16)
                Divider()
                content.id(page).scrollContentBackground(.hidden)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(SilkTheme.paper)
        }
        .onAppear {
            let color = capture.preferences.shadowColor
            shadowColor = Color(cgColor: color.copy(alpha: 1) ?? color)
        }
        .onChange(of: shadowColor) { _, color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            UserDefaults.standard.set([rgb.redComponent, rgb.greenComponent, rgb.blueComponent], forKey: "capture.shadowColor")
        }
    }

    @ViewBuilder private var content: some View {
        switch page ?? .capture {
        case .capture:
            Form {
                Section("快捷键") {
                    HotkeySettings(capture: capture, action: .capture)
                    HotkeySettings(capture: capture, action: .lastRegion)
                    HotkeySettings(capture: capture, action: .delayed)
                    HotkeySettings(capture: capture, action: .scrollCapture)
                    Picker("倒计时", selection: $delay) {
                        Text("3 秒").tag(3)
                        Text("5 秒").tag(5)
                    }
                }
                Section("截图效果") {
                    Picker("截图外框", selection: $screenshotFrame) {
                        ForEach(ScreenshotFrame.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Text("用于新截取的单张图片。历史保留无框版本，方便重新编辑和拼接。")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("选区辅助十字线", isOn: $crosshair)
                    Toggle("截取光标", isOn: $cursor)
                    Slider(value: $corner, in: 0...36, step: 1) { Text("框选圆角 · \(Int(corner)) pt") }
                    Toggle("添加阴影", isOn: $shadow)
                    if shadow {
                        Slider(value: $shadowRadius, in: 0...36, step: 1) { Text("阴影大小 · \(Int(shadowRadius)) pt") }
                        ColorPicker("阴影颜色", selection: $shadowColor, supportsOpacity: false)
                    }
                }
                Section("保存与连贯动作") {
                    Picker("保存格式", selection: $format) {
                        Text("PNG").tag(CapturePreferences.Format.png)
                        Text("JPG").tag(CapturePreferences.Format.jpg)
                    }
                    if format == .jpg {
                        Slider(value: $jpgQuality, in: 0.1...1, step: 0.01) {
                            Text("JPG 质量 · \(Int((jpgQuality * 100).rounded()))%")
                        }
                    }
                    FolderSettings()
                    Picker("双击选区", selection: $doubleClick) {
                        Text("拷贝到剪贴板").tag(CapturePreferences.DoubleClick.copy)
                        Text("保存到文件").tag(CapturePreferences.DoubleClick.save)
                        Text("贴图到屏幕").tag(CapturePreferences.DoubleClick.pin)
                    }
                    Toggle("保存时同时拷贝", isOn: $copyOnSave)
                    Toggle("输出标准 sRGB", isOn: $srgb)
                    Toggle("截图提示音", isOn: $sound)
                }
            }.formStyle(.grouped)
        case .markup:
            Form {
                Section("工具快捷键") {
                    LabeledContent("矩形", value: "1 / R")
                    LabeledContent("箭头", value: "2 / A")
                    LabeledContent("文字", value: markupTPins ? "3" : "3 / T")
                    LabeledContent("序号", value: "4 / N")
                    LabeledContent("马赛克", value: "5 / M")
                    LabeledContent("高亮", value: "6 / H")
                }
                Section("操作快捷键") {
                    LabeledContent("贴图", value: markupTPins ? "T / P" : "P")
                    Toggle("用 T 贴图，文字使用 3", isOn: $markupTPins)
                    Button("恢复默认快捷键") { markupTPins = false }.disabled(!markupTPins)
                    LabeledContent("OCR", value: "O")
                    LabeledContent("撤销 / 重做", value: "⌘Z / ⇧⌘Z")
                }
            }.formStyle(.grouped)
        case .pin:
            Form {
                Section("快捷键") {
                    HotkeySettings(capture: capture, action: .pinClipboard)
                    HotkeySettings(capture: capture, action: .togglePins)
                }
                Section("贴图外观") {
                    Picker("双击贴图", selection: $pinDoubleClick) {
                        Text("缩成 64 pt 缩略图").tag(CapturePreferences.PinDoubleClick.collapse)
                        Text("关闭贴图").tag(CapturePreferences.PinDoubleClick.close)
                    }
                    Slider(value: $pinCorner, in: 0...24, step: 1) { Text("默认圆角 · \(Int(pinCorner)) pt") }
                    Slider(value: $pinOpacity, in: 0.2...1, step: 0.01) {
                        Text("默认不透明度 · \(Int((pinOpacity * 100).rounded()))%")
                    }
                    Toggle("新贴图固定在当前桌面", isOn: $pinSingleSpace)
                }
            }.formStyle(.grouped)
        case .ocr:
            Form {
                HotkeySettings(capture: capture, action: .ocr)
                Toggle("默认去换行", isOn: $ocrMerge)
                Toggle("直接框选后拷贝文字，跳过结果窗口", isOn: $ocrCopyOnly)
            }.formStyle(.grouped)
        case .general:
            PermissionsSettings(center: capture.permissions, hotkeys: capture.hotkeys, watcher: capture.screenshotFolder)
        case .ai:
            AISettings()
        }
    }
}

private struct FolderSettings: View {
    @State private var folder = SaveLocationService.folderName
    @State private var error: String?

    var body: some View {
        LabeledContent("默认保存位置") {
            VStack(alignment: .trailing) {
                Text(folder ?? "每次存储时选择位置").lineLimit(2)
                HStack {
                    Button("选择文件夹…") {
                        Task {
                            do {
                                try await SaveLocationService.chooseFolder()
                                folder = SaveLocationService.folderName
                                error = nil
                            } catch {
                                self.error = "无法保存文件夹访问权限，请重新选择。"
                            }
                        }
                    }
                    if folder != nil {
                        Button("清除") {
                            SaveLocationService.clearFolder()
                            folder = nil
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
    }
}
