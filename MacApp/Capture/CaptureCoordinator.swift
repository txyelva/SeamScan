import AppKit
import CaptureKit
import MarkupKit
import ScanSewAppCore
import SwiftUI
import StitchKit

@MainActor
final class CaptureCoordinator {
    let permissions = PermissionCenter(checker: MacPermissionChecker())
    let hotkeys = HotkeyCenter()
    let pins = PinManager()
    let history = CaptureHistory()
    let preferences = CapturePreferences()
    private enum Mode { case selection, ocr, lastRegion, delayed, scroll }
    private var mode = Mode.selection
    private var scrollHUD: ScrollCaptureHUD?
    var onPresentStitch: ((StitchRecentPreview, String?) -> Void)?
    let screenshotFolder = ScreenshotFolderWatcher()
    private let ocr = OCRResultToast()
    private(set) var editor: NSWindow?
    var onPresentEditor: ((NSWindow) -> Void)?
    private let thumbnail = FloatingThumbnail()
    var onPermissionNeeded: (() -> Void)?
    private var panels: [OverlayPanel] = []
    private var views: [SelectionView] = []
    private var session: CaptureSession?
    private var phase: CapturePhase = .idle
    private var hoveredWindow: CaptureWindow?
    private var hotkeyRecording = false

    func installHotkey() {
        hotkeys.onAction = { [weak self] action in
            guard let self, !self.hotkeyRecording else { return }
            switch action {
            case .scrollCapture: self.startScrollCapture()
            case .capture: self.start()
            case .lastRegion: self.captureLastRegion()
            case .delayed: self.captureDelayed()
            case .ocr: self.startOCR()
            case .pinClipboard: self.pinClipboard()
            case .togglePins: self.pins.toggleHidden()
            }
        }
        for action in HotkeyAction.allCases {
            do { try hotkeys.register(hotkeys.binding(for: action), for: action) }
            catch { NSLog("截屏快捷键未注册：%@", error.localizedDescription) }
        }
    }

    func beginRecording() {
        hotkeyRecording = true
        hotkeys.suspend()
    }

    func endRecording() {
        hotkeyRecording = false
        installHotkey()
    }

    func start() { start(.selection) }
    func retryAfterScreenPermission() { start(mode) }
    func startScrollCapture() { start(.scroll) }
    func startOCR() { start(.ocr) }
    func captureLastRegion() {
        guard phase == .idle else { return }
        guard preferences.lastRegion != nil else {
            let alert = NSAlert()
            alert.messageText = "还没有上次选区"
            alert.informativeText = "请先框选一块区域并完成截图。"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        start(.lastRegion)
    }
    func captureDelayed() { start(.delayed) }

    private func start(_ mode: Mode) {
        guard phase == .idle else { return }
        self.mode = mode
        transition(to: .freezing)
        thumbnail.dismiss()
        Task {
            guard await permissions.recheck().screenRecording == .authorized else {
                reset()
                onPermissionNeeded?()
                return
            }
            do {
                if mode == .delayed { try await countdown() }
                let displays = NSScreen.screens.compactMap(Self.descriptor)
                let windowIDs = Set(NSApp.windows.compactMap { CGWindowID(exactly: $0.windowNumber) })
                let frozen = try await CaptureSession.freeze(displays: displays,
                    ownPID: ProcessInfo.processInfo.processIdentifier, excluding: windowIDs, showsCursor: preferences.showsCursor)
                guard displays == NSScreen.screens.compactMap(Self.descriptor) else {
                    throw CaptureSession.Failure.missingDisplay
                }
                session = frozen
                switch mode {
                case .selection, .ocr, .scroll: showOverlays(frozen.displays)
                case .lastRegion, .delayed:
                    try await deliverFrozen(frozen, mode: mode)
                    reset()
                }
            } catch {
                reset()
                if await permissions.recheck().screenRecording == .authorized {
                    showError("无法冻结屏幕，请重新截屏。", error: error)
                } else {
                    onPermissionNeeded?()
                }
            }
        }
    }

    private func countdown() async throws {
        let mouse = NSEvent.mouseLocation
        let frame = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let panel = NSPanel(contentRect: CGRect(x: frame.midX - 45, y: frame.maxY - 76, width: 90, height: 48),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        defer { panel.orderOut(nil) }
        for second in stride(from: preferences.delay, through: 1, by: -1) {
            panel.contentView = NSHostingView(rootView: Text("\(second)")
                .font(.title.monospacedDigit()).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.regularMaterial, in: .capsule))
            panel.orderFrontRegardless()
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func deliverFrozen(_ frozen: CaptureSession, mode: Mode) async throws {
        let mouse = NSEvent.mouseLocation
        let previous = mode == .lastRegion ? preferences.lastRegion : nil
        let frame = mode == .lastRegion
            ? frozen.displays.first { $0.descriptor.displayID == previous?.displayID }
            : frozen.displays.first { $0.descriptor.appKitFrame.contains(mouse) } ?? frozen.displays.first
        guard let frame else { throw CaptureSession.Failure.missingDisplay }
        var image = frame.image
        if let previous {
            let global = ScreenGeometry.localToGlobal(previous.displayLocalPointRect, display: frame.descriptor)
            guard let rect = ScreenGeometry.selection(global, displays: [frame.descriptor],
                startingDisplayID: frame.descriptor.displayID,
                pointPixelScales: [frame.descriptor.displayID: frame.scale]),
                  rect.displayLocalPointRect == previous.displayLocalPointRect,
                  let crop = image.cropping(to: rect.pixelRect)
            else { throw CaptureSession.Failure.missingDisplay }
            image = crop
        }
        try await finish(.copy, image: image, region: previous != nil, scale: frame.scale,
                         visibleFrame: frame.descriptor.appKitFrame)
    }

    private var doubleClickDelivery: CaptureDelivery {
        switch preferences.doubleClick {
        case .copy: .copy
        case .save: .save
        case .pin: .pin
        }
    }

    func screenParametersChanged() {
        scrollHUD?.finish(reason: .sizeChanged)
        if phase == .selecting || phase == .confirming { reset() }
    }

    private static func descriptor(_ screen: NSScreen) -> DisplayDescriptor? {
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return nil }
        return DisplayDescriptor(displayID: id, appKitFrame: screen.frame, cgBounds: CGDisplayBounds(id),
                                 backingScaleFactor: screen.backingScaleFactor)
    }

    private func transition(to next: CapturePhase) {
        precondition(phase.allows(next))
        phase = next
    }

    private func showOverlays(_ frames: [FrozenDisplay]) {
        transition(to: .selecting)
        for frozen in frames {
            let view = SelectionView(frozen: frozen)
            view.crosshair = preferences.crosshair
            view.doubleClickDelivery = doubleClickDelivery
            view.directOCR = mode == .ocr
            let panel = OverlayPanel(frame: frozen.descriptor.appKitFrame, view: view)
            view.onHover = { [weak self, weak view] point in
                guard let self, let view else { return }
                self.hover(point, in: view)
            }
            view.onStart = { [weak self] in
                guard let self else { return }
                if self.phase == .confirming { self.transition(to: .selecting) }
                self.hoveredWindow = nil
                self.views.forEach { $0.resetSelection() }
            }
            view.onClick = { [weak self, weak view] point in
                guard let self, let view, self.phase == .selecting else { return }
                guard self.mode != .ocr, self.mode != .scroll else { return }
                self.hover(point, in: view)
                if let window = self.hoveredWindow {
                    self.transition(to: .confirming)
                    self.deliver(.copy, from: view, windowID: window.id)
                }
            }
            view.onConfirm = { [weak self, weak view] in
                guard let self, let view else { return }
                self.transition(to: .confirming)
                if self.mode == .ocr { self.deliver(.ocr, from: view) }
                if self.mode == .scroll { self.deliver(.scroll, from: view) }
            }
            view.onCancel = { [weak self] in self?.reset() }
            view.onDeliver = { [weak self, weak view] action in
                guard let view else { return }
                self?.deliver(action, from: view)
            }
            panels.append(panel)
            views.append(view)
            panel.orderFrontRegardless()
        }
        let point = NSEvent.mouseLocation
        if let index = panels.firstIndex(where: { $0.frame.contains(point) }) ?? panels.indices.first {
            panels[index].makeKey()
            panels[index].makeFirstResponder(views[index])
            let frame = panels[index].frame
            hover(CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y), in: views[index])
        }
    }

    private func hover(_ point: CGPoint?, in view: SelectionView) {
        guard mode != .ocr, phase == .selecting, views.allSatisfy({ $0.selection == nil }) else { return }
        let display = view.frozen.descriptor
        let hit = point.flatMap { point in
            session?.hitTester.window(at: ScreenGeometry.localToGlobal(
                CGRect(origin: point, size: .zero), display: display).origin)
        }
        hoveredWindow = hit
        for candidate in views {
            let bounds = candidate.frozen.descriptor
            let clipped = hit?.frame.intersection(bounds.cgBounds)
            candidate.highlight = clipped.flatMap {
                $0.isEmpty ? nil : ScreenGeometry.globalToLocal($0, display: bounds)
            }
        }
    }

    private func deliver(_ action: CaptureDelivery, from view: SelectionView, windowID: CGWindowID? = nil) {
        guard phase == .confirming else { return }
        let region = view.selection.flatMap { view.pixelSelection(for: $0) }
        if action == .scroll, let region {
            let local = region.pixelAlignedLocalPointRect
            let display = view.frozen.descriptor.appKitFrame
            let selection = CGRect(x: display.minX + local.minX, y: display.maxY - local.maxY,
                                   width: local.width, height: local.height)
            let visible = NSScreen.screens.first { $0.frame == display }?.visibleFrame ?? display
            transition(to: .delivering)
            closeOverlays()
            session = nil
            do {
                let hud = try ScrollCaptureHUD(region: region, selection: selection, visible: visible, hotkeys: hotkeys)
                scrollHUD = hud
                hud.onComplete = { [weak self] result, message in
                    guard let self else { return }
                    self.scrollHUD = nil
                    self.reset()
                    switch result {
                    case .success(let preview): self.onPresentStitch?(preview, message)
                    case .failure(let error): self.showError("无法完成滚动截屏。", error: error)
                    case nil: break
                    }
                }
            } catch {
                reset()
                showError("无法开始滚动截屏。", error: error)
            }
            return
        }
        let pixels = region?.pixelRect
        if let region, windowID == nil { preferences.lastRegion = region }
        guard windowID != nil || pixels != nil else { return }
        let visibleFrame = NSScreen.screens.first {
            Self.descriptor($0)?.displayID == view.frozen.descriptor.displayID
        }?.visibleFrame ?? view.frozen.descriptor.appKitFrame
        view.canvas?.finishText(commit: true)
        let marked = view.canvas?.document
        transition(to: .delivering)
        closeOverlays()

        Task {
            defer { reset() }
            do {
                let image: CGImage?
                if let windowID, let session {
                    image = try await session.captureWindow(windowID)
                } else if let marked {
                    image = try await Self.render(marked)
                } else if let pixels {
                    image = view.frozen.image.cropping(to: pixels)
                } else {
                    image = nil
                }
                guard let image else { throw CocoaError(.fileReadCorruptFile) }
                try await finish(action, image: image, region: windowID == nil, scale: view.frozen.scale,
                                 visibleFrame: visibleFrame)
            } catch {
                showError("无法完成截图，请重新截屏。", error: error)
            }
        }
    }

    private func finish(_ action: CaptureDelivery, image: CGImage, region: Bool, scale: CGFloat,
                        visibleFrame: CGRect) async throws {
        if preferences.sound { NSSound(named: "Tink")?.play() }
        if action == .ocr {
            ocr.recognize(image, merged: preferences.ocrMerge, copyOnly: mode == .ocr && preferences.ocrCopyOnly)
            return
        }
        let frame = preferences.screenshotFrame
        let result = try await Self.applyEffects(image, corner: region ? preferences.corner * scale : 0,
            shadow: preferences.shadow * scale, sRGB: preferences.standardRGB, color: preferences.shadowColor)
        let original = try await CaptureFile.make(result)
        await history.record(original)
        let file = frame == .plain ? original : try await Self.framed(result, style: frame)
        if try await perform(action, file: file),
           UserDefaults.standard.object(forKey: "capture.showThumbnail") as? Bool ?? true {
            showThumbnail(file, visibleFrame: visibleFrame)
        }
    }

    @concurrent
    private static func framed(_ image: CGImage, style: ScreenshotFrame) async throws -> CaptureFile {
        try await CaptureFile.make(style.applying(to: image))
    }

    @concurrent
    private static func applyEffects(_ image: CGImage, corner: CGFloat, shadow: CGFloat, sRGB: Bool,
                                     color: CGColor) async throws -> CGImage {
        guard let result = CaptureEffects.render(image, corner: corner, shadow: shadow, sRGB: sRGB,
                                                 shadowColor: color) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return result
    }

    private func showThumbnail(_ file: CaptureFile, visibleFrame: CGRect) {
        thumbnail.show(file, visibleFrame: visibleFrame) { [weak self] action in
            do { _ = try await self?.perform(action, file: file) }
            catch { self?.showError("交付截图失败，请重试。", error: error) }
        }
    }

    private func perform(_ action: CaptureDelivery, file: CaptureFile) async throws -> Bool {
        switch action {
        case .scroll: return false
        case .pin:
            pins.add(file) { [weak self] action, file in
                Task { await self?.performFromPanel(action, file: file) }
            }
            return false
        case .ocr:
            ocr.recognize(file.image, merged: preferences.ocrMerge)
            return false
        case .markup:
            showEditor(file)
            return false
        case .copy:
            try await PasteboardService.copy(file)
            return true
        case .save:
            guard try await SaveLocationService.save(file) else { return false }
            if preferences.copyOnSave {
                do { try await PasteboardService.copy(file) }
                catch { showError("截图已保存，但未能拷贝到剪贴板。", error: error) }
            }
            return true
        }
    }

    func pinClipboard() {
        do {
            let board = NSPasteboard.general
            guard let image = NSImage(pasteboard: board),
                  let raster = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            Task {
                do {
                    let file = try await CaptureFile.make(raster)
                    _ = try await perform(.pin, file: file)
                } catch {
                    showError("无法贴出剪贴板图片。", error: error)
                }
            }
        } catch {
            showError("请先拷贝一张图片。", error: error)
        }
    }

    func performFromPanel(_ action: CaptureDelivery, file: CaptureFile) async {
        do { _ = try await perform(action, file: file) }
        catch { showError("交付截图失败，请重试。", error: error) }
    }

    @concurrent
    private static func render(_ document: MarkupDocument) async throws -> CGImage {
        guard !document.items.isEmpty else { return document.baseImage }
        return try MarkupRenderer().render(document)
    }

    private func showEditor(_ file: CaptureFile) {
        let available = NSScreen.main?.visibleFrame.size ?? CGSize(width: 900, height: 600)
        let scale = min(1, available.width * 0.78 / CGFloat(file.image.width),
                        available.height * 0.75 / CGFloat(file.image.height))
        let size = CGSize(width: CGFloat(file.image.width) * scale, height: CGFloat(file.image.height) * scale)
        let canvas = MarkupCanvasView(image: file.image, frame: CGRect(origin: .zero, size: size))
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "截图标注"
        window.isReleasedWhenClosed = false
        canvas.onCancel = { [weak window] in window?.close() }
        canvas.onAction = { [weak self, weak canvas, weak window] action in
            guard let self, let canvas else { return }
            canvas.finishText(commit: true)
            let document = canvas.document
            Task {
                do {
                    let image = try await Self.render(document)
                    if action == .ocr {
                        self.ocr.recognize(image, merged: self.preferences.ocrMerge)
                        return
                    }
                    let result = try await CaptureFile.make(image)
                    let delivered = try await self.perform(action, file: result)
                    if delivered || action == .pin { window?.close() }
                } catch {
                    self.showError("交付标注失败，请重试。", error: error)
                }
            }
        }
        let toolbar = NSHostingView(rootView: MarkupToolbar(canvas: canvas,
            action: { [weak canvas] in canvas?.onAction?($0) },
            cancel: { [weak window] in window?.close() }))
        toolbar.frame.size = toolbar.fittingSize
        let width = max(size.width, toolbar.frame.width) + 16
        let height = size.height + toolbar.frame.height + 16
        let content = NSView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        canvas.frame.origin = CGPoint(x: (width - size.width) / 2, y: toolbar.frame.height + 8)
        toolbar.frame.origin = CGPoint(x: (width - toolbar.frame.width) / 2, y: 4)
        content.addSubview(canvas)
        content.addSubview(toolbar)
        window.contentView = content
        window.setContentSize(content.frame.size)
        window.center()
        editor?.close()
        editor = window
        onPresentEditor?(window)
        window.makeFirstResponder(canvas)
    }

    private func closeOverlays() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        views.removeAll()
    }

    private func reset() {
        closeOverlays()
        session = nil
        hoveredWindow = nil
        transition(to: .idle)
    }

    private func showError(_ message: String, error: Error) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = error.localizedDescription
        NSApp.activate()
        alert.runModal()
    }
}
