import AppKit
import Carbon
import CaptureKit
import SwiftUI

struct HotkeySettings: View {
    let capture: CaptureCoordinator
    let action: HotkeyAction
    @State private var monitor: Any?
    @State private var recording = false
    @State private var binding = HotkeyBinding.defaultCapture
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent(action.title) {
                Button(recording ? "请按快捷键…" : label(binding)) { beginRecording() }
                    .disabled(recording)
                    .accessibilityHint("录制新快捷键")
                Button("恢复默认") {
                    stopRecording()
                    apply(action.defaultBinding)
                }
            }
            if recording { Text("按 Esc 取消录制。").foregroundStyle(.secondary) }
            if !message.isEmpty { Text(message).foregroundStyle(.red) }
        }
        .onAppear { binding = capture.hotkeys.binding(for: action) }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
    }

    private func beginRecording() {
        guard !recording else { return }
        capture.beginRecording()
        message = ""
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = UInt32(event.keyCode)
            let flags = event.modifierFlags
            MainActor.assumeIsolated {
                if keyCode == 53 {
                    stopRecording()
                } else {
                    let modifiers = (flags.contains(.command) ? HotkeyBinding.command : 0)
                        | (flags.contains(.control) ? HotkeyBinding.control : 0)
                        | (flags.contains(.option) ? HotkeyBinding.option : 0)
                        | (flags.contains(.shift) ? HotkeyBinding.shift : 0)
                    let candidate = HotkeyBinding(keyCode: keyCode, modifiers: modifiers)
                    apply(candidate)
                    if message.isEmpty { stopRecording() }
                }
            }
            return nil
        }
    }

    private func stopRecording() {
        guard recording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        capture.endRecording()
    }

    private func apply(_ candidate: HotkeyBinding) {
        do {
            try capture.hotkeys.register(candidate, for: action)
            binding = candidate
            message = ""
        } catch {
            message = error.localizedDescription
        }
    }

    private func label(_ binding: HotkeyBinding) -> String {
        let modifiers = (binding.modifiers & HotkeyBinding.control != 0 ? "⌃" : "")
            + (binding.modifiers & HotkeyBinding.option != 0 ? "⌥" : "")
            + (binding.modifiers & HotkeyBinding.shift != 0 ? "⇧" : "")
            + (binding.modifiers & HotkeyBinding.command != 0 ? "⌘" : "")
        let special: [UInt32: String] = [
            36: "↩", 48: "⇥", 49: "空格", 51: "⌫", 76: "⌤", 117: "⌦",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        if let key = special[binding.keyCode] { return modifiers + key }
        let layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        guard let data = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData) else {
            return modifiers + "键位 \(binding.keyCode)"
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(layoutData) else { return modifiers + "键位 \(binding.keyCode)" }
        let keyboard = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKey: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(keyboard, UInt16(binding.keyCode), UInt16(kUCKeyActionDisplay),
                                    0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                    &deadKey, characters.count, &length, &characters)
        let key = String(decoding: characters.prefix(length), as: UTF16.self)
        return modifiers + (status == noErr && !key.isEmpty && key.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700
        } ? key.uppercased() : "键位 \(binding.keyCode)")
    }
}

extension HotkeyAction {
    var title: String {
        switch self {
        case .capture: "区域/窗口截屏"
        case .lastRegion: "截图上次区域"
        case .delayed: "延时全屏截图"
        case .ocr: "直接框选 OCR"
        case .pinClipboard: "从剪贴板贴图"
        case .scrollCapture: "滚动截屏"
        case .togglePins: "隐藏/显示全部贴图"
        }
    }
}
