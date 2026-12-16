import AppKit
import CaptureKit
import SwiftUI

final class OCRResultToast {
    private var panel: NSPanel?
    private var task: Task<Void, Never>?

    func recognize(_ image: CGImage, merged: Bool = false, copyOnly: Bool = false) {
        task?.cancel()
        panel?.orderOut(nil)
        panel = nil
        if !copyOnly { show(.working) }
        task = Task { [weak self] in
            do {
                let text = try await SnippetOCR().recognize(image)
                try Task.checkCancellation()
                if text.isEmpty {
                    self?.show(.message("未识别到文字，可换一张更清晰的截图。"))
                } else {
                    let copied = Self.copy(merged ? SnippetOCR.format(text, as: .merged) : text)
                    if !copyOnly || !copied { self?.show(.result(text, copied, merged)) }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.show(.message("识别失败，请重试。"))
            }
        }
    }

    private func show(_ state: OCRToastContent.Status) {
        if let panel {
            panel.contentView = content(state)
            return
        }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 900, height: 600)
        let frame = CGRect(x: visible.maxX - 356, y: visible.minY + 28, width: 328, height: 192)
        let panel = ToastPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.onDismiss = { [weak self] in self?.dismiss() }
        panel.contentView = content(state)
        self.panel = panel
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func content(_ state: OCRToastContent.Status) -> NSView {
        NSHostingView(rootView: OCRToastContent(status: state, close: { [weak self] in self?.dismiss() }))
    }

    private func dismiss() {
        task?.cancel()
        task = nil
        panel?.orderOut(nil)
        panel = nil
    }

    static func copy(_ text: String) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }
}

private final class ToastPanel: NSPanel {
    var onDismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onDismiss?() }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 { onDismiss?() } else { super.sendEvent(event) }
    }
}

private struct OCRToastContent: View {
    enum Status { case working, message(String), result(String, Bool, Bool) }
    let status: Status
    let close: () -> Void
    @State private var original = ""
    @State private var mergedText = ""
    @State private var merged = false
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("截图识字").font(.headline)
                Spacer()
                Button("关闭 Esc", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.plain)
            }
            switch status {
            case .working:
                ProgressView("正在识别…").controlSize(.small)
                Spacer()
            case let .message(message):
                Text(message)
                Spacer()
            case let .result(text, copied, merge):
                TextEditor(text: merged ? $mergedText : $original)
                    .font(.system(size: 13))
                    .onAppear {
                        merged = merge
                        original = text
                        mergedText = SnippetOCR.format(text, as: .merged)
                        note = copied ? "已拷贝" : "拷贝失败"
                    }
                HStack {
                    Toggle("去换行", isOn: $merged)
                        .onChange(of: original) { _, current in
                            mergedText = SnippetOCR.format(current, as: .merged)
                        }
                        .onChange(of: merged) { _, _ in copy() }
                    Spacer()
                    Text(note).font(.caption).foregroundStyle(.secondary)
                    Button("拷贝", action: copy)
                }
            }
        }
        .padding(12)
        .frame(width: 328, height: 192)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
    }

    private func copy() {
        note = OCRResultToast.copy(merged ? mergedText : original) ? "已拷贝" : "拷贝失败"
    }
}
