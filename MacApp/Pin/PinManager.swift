import AppKit
import CaptureKit
import Observation

@Observable
final class PinManager {
    private(set) var state = PinState()
    @ObservationIgnored private var panels: [UUID: PinPanel] = [:]

    func add(_ file: CaptureFile, deliver: @escaping (CaptureDelivery, CaptureFile) -> Void) {
        let preferences = CapturePreferences()
        let id = state.add()
        state.setOpacity(preferences.pinOpacity, for: id)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 900, height: 600)
        let backing = screen?.backingScaleFactor ?? 1
        let original = CGSize(width: CGFloat(file.image.width) / backing, height: CGFloat(file.image.height) / backing)
        state.setScale(min(1, visible.width * 0.6 / original.width, visible.height * 0.6 / original.height), for: id)
        let panel = PinPanel(frame: .zero)
        if preferences.pinSingleSpace { panel.collectionBehavior = [.ignoresCycle] }
        panel.alphaValue = state.pins.first { $0.id == id }?.opacity ?? 1
        let content = PinContentView(file: file)
        content.wantsLayer = true
        content.layer?.cornerRadius = preferences.pinCorner
        content.layer?.masksToBounds = true
        content.toolTip = "拖动移动贴图，按住 ⌘ 拖出 PNG"
        let menu = NSMenu()
        menu.addItem(item("编辑标注") { deliver(.markup, file) })
        menu.addItem(item("OCR 识字") { deliver(.ocr, file) })
        menu.addItem(item("拷贝") { deliver(.copy, file) })
        menu.addItem(item("存储") { deliver(.save, file) })
        menu.addItem(.separator())
        menu.addItem(item("开启鼠标穿透") { [weak self] in
            self?.state.enableClickThrough(id)
            self?.refresh()
        })
        menu.addItem(item("关闭") { [weak self] in
            self?.panels.removeValue(forKey: id)?.orderOut(nil)
            self?.state.remove(id)
        })
        content.menu = menu
        panel.contentView = content
        panels[id] = panel

        content.onToggleCollapsed = { [weak self, weak panel] in
            guard let self, let panel else { return }
            if CapturePreferences().pinDoubleClick == .close {
                self.panels.removeValue(forKey: id)?.orderOut(nil)
                self.state.remove(id)
                return
            }
            let frame = panel.frame
            self.state.toggleCollapsed(id)
            self.resize(id, original: original, anchor: CGPoint(x: frame.midX, y: frame.midY),
                        relative: CGPoint(x: 0.5, y: 0.5))
        }
        content.onScroll = { [weak self, weak panel] event in
            guard let self, let panel, let pin = self.state.pins.first(where: { $0.id == id }) else { return }
            if event.modifierFlags.contains(.option) {
                self.state.setOpacity(pin.opacity + event.scrollingDeltaY * 0.012, for: id)
                panel.alphaValue = self.state.pins.first { $0.id == id }?.opacity ?? 1
            } else if !pin.isCollapsed {
                let local = event.locationInWindow
                self.state.setScale(pin.scale * exp(event.scrollingDeltaY * 0.016), for: id)
                self.resize(id, original: original, anchor: panel.convertPoint(toScreen: local),
                            relative: CGPoint(x: local.x / panel.frame.width, y: local.y / panel.frame.height))
            }
        }
        panel.onMoveBy = { [weak panel] dx, dy in
            guard let panel else { return }
            panel.setFrameOrigin(panel.frame.origin.applying(CGAffineTransform(translationX: dx, y: dy)))
        }
        resize(id, original: original, anchor: CGPoint(x: visible.midX, y: visible.midY), relative: CGPoint(x: 0.5, y: 0.5))
        refresh()
    }

    func toggleHidden() {
        state.toggleHidden()
        refresh()
    }

    func clearClickThrough() {
        state.clearClickThrough()
        refresh()
    }

    private func resize(_ id: UUID, original: CGSize, anchor: CGPoint, relative: CGPoint) {
        guard let panel = panels[id], let pin = state.pins.first(where: { $0.id == id }) else { return }
        let size = pin.size(for: original)
        panel.setFrame(CGRect(x: anchor.x - size.width * relative.x, y: anchor.y - size.height * relative.y,
                              width: size.width, height: size.height), display: true)
    }

    private func refresh() {
        for pin in state.pins {
            guard let panel = panels[pin.id] else { continue }
            panel.ignoresMouseEvents = pin.isClickThrough
            (panel.contentView as? PinContentView)?.clickThrough = pin.isClickThrough
            if state.isHidden { panel.orderOut(nil) } else if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    private func item(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        let target = PinMenuAction(action)
        let item = NSMenuItem(title: title, action: #selector(PinMenuAction.invoke), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        return item
    }
}

private final class PinMenuAction: NSObject {
    private let run: () -> Void

    init(_ run: @escaping () -> Void) { self.run = run }

    @objc func invoke() { run() }
}
