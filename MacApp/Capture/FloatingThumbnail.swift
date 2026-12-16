import AppKit
import SwiftUI

final class FloatingThumbnail {
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    private let clock = ContinuousClock()
    private var deadline: ContinuousClock.Instant?
    private var remaining: Duration = .seconds(5)
    private var hovering = false
    private var interacting = false

    func show(_ file: CaptureFile, visibleFrame: CGRect, deliver: @escaping (CaptureDelivery) async -> Void) {
        dismiss()
        let size = CGSize(width: 220, height: 160)
        let frame = CGRect(x: visibleFrame.maxX - size.width - 16, y: visibleFrame.minY + 16,
                           width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.contentView = NSHostingView(rootView: ThumbnailContent(file: file, action: { [weak self, weak panel] action in
            guard let self, let panel, self.panel === panel, !self.interacting else { return }
            self.interacting = true
            self.pauseDismissal()
            Task {
                await deliver(action)
                guard self.panel === panel else { return }
                self.interacting = false
                self.scheduleDismissal()
            }
        }, close: { [weak self] in self?.dismiss() }, hover: { [weak self, weak panel] inside in
            guard let self, let panel, self.panel === panel else { return }
            self.hovering = inside
            if inside { self.pauseDismissal() } else { self.scheduleDismissal() }
        }))
        self.panel = panel
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        scheduleDismissal()
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        deadline = nil
        let previousPanel = panel
        panel = nil
        previousPanel?.orderOut(nil)
        remaining = .seconds(5)
        hovering = false
        interacting = false
    }

    private func pauseDismissal() {
        if let deadline { remaining = max(.zero, clock.now.duration(to: deadline)) }
        deadline = nil
        dismissTask?.cancel()
        dismissTask = nil
    }

    private func scheduleDismissal() {
        guard !hovering, !interacting, dismissTask == nil, let panel else { return }
        let deadline = clock.now.advanced(by: remaining)
        self.deadline = deadline
        dismissTask = Task { [weak self, weak panel, clock] in
            do {
                try await clock.sleep(until: deadline)
                guard let panel else { return }
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.18
                    panel.animator().alphaValue = 0
                }, completionHandler: nil)
                try await Task.sleep(for: .milliseconds(200))
                self?.dismiss()
            } catch {
                panel?.alphaValue = 1
            }
        }
    }
}

private struct ThumbnailContent: View {
    let file: CaptureFile
    let action: (CaptureDelivery) -> Void
    let close: () -> Void
    let hover: (Bool) -> Void

    var body: some View {
        VStack(spacing: 6) {
            ThumbnailDragView(file: file)
                .frame(height: 107)
                .clipShape(.rect(cornerRadius: 8))
                .accessibilityLabel("截图缩略图，可拖出 PNG")
            HStack {
                Button("标注", systemImage: "pencil") { action(.markup) }.help("标注")
                Button("贴图", systemImage: "pin") { action(.pin) }.help("贴图")
                Button("OCR", systemImage: "text.viewfinder") { action(.ocr) }.help("OCR")
                Button("拷贝", systemImage: "document.on.document") { action(.copy) }.help("拷贝")
                Button("存储", systemImage: "arrow.down.to.line") { action(.save) }.help("存储")
                Button("关闭", systemImage: "xmark", action: close).help("关闭")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
        .padding(10)
        .frame(width: 220, height: 160)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .onHover(perform: hover)
    }
}

struct ThumbnailDragView: NSViewRepresentable {
    let file: CaptureFile

    func makeNSView(context: Context) -> DragImage { DragImage(file: file) }
    func updateNSView(_ nsView: DragImage, context: Context) {}

    class DragImage: NSImageView, NSDraggingSource {
        let file: CaptureFile
        private var started = false

        init(file: CaptureFile) {
            self.file = file
            super.init(frame: .zero)
            image = NSImage(cgImage: file.image, size: .zero)
            imageScaling = .scaleProportionallyUpOrDown
        }

        required init?(coder: NSCoder) { nil }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { started = false }

        override func mouseDragged(with event: NSEvent) {
            guard !started, let image else { return }
            started = true
            do {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("ScanSewCaptureDrag")
                let folder = root.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appendingPathComponent(file.filename)
                try file.png.write(to: url, options: .atomic)
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                item.setDraggingFrame(bounds, contents: image)
                beginDraggingSession(with: [item], event: event, source: self)
                Self.reapOldFiles(in: root)
            } catch {
                if let window { NSAlert(error: error).beginSheetModal(for: window) }
            }
        }

        private static func reapOldFiles(in root: URL) {
            Task.detached(priority: .utility) {
                let folders = try? FileManager.default.contentsOfDirectory(at: root,
                                                includingPropertiesForKeys: [.creationDateKey])
                for folder in folders ?? [] {
                    if let date = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate,
                       date < Date.now.addingTimeInterval(-86_400) {
                        try? FileManager.default.removeItem(at: folder)
                    }
                }
            }
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}
