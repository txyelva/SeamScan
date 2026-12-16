import AppKit
import CaptureKit
import SwiftUI

enum CaptureDelivery { case copy, save, pin, ocr, markup, scroll }

final class SelectionView: NSView {
    let frozen: FrozenDisplay
    private let image: NSImage
    private var tracking: NSTrackingArea?
    private var start: CGPoint?
    private var current: CGPoint? { didSet { needsDisplay = true } }
    private var cursor: CGPoint? { didSet { needsDisplay = true } }
    var crosshair = true
    var doubleClickDelivery = CaptureDelivery.copy
    var directOCR = false
    var highlight: CGRect? { didSet { needsDisplay = true } }
    private(set) var selection: CGRect? { didSet { needsDisplay = true } }
    private(set) var canvas: MarkupCanvasView?
    private var toolbar: NSView?
    var onHover: ((CGPoint?) -> Void)?
    var onStart: (() -> Void)?
    var onClick: ((CGPoint) -> Void)?
    var onConfirm: (() -> Void)?
    var onDeliver: ((CaptureDelivery) -> Void)?
    var onCancel: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(frozen: FrozenDisplay) {
        self.frozen = frozen
        image = NSImage(cgImage: frozen.image, size: frozen.descriptor.appKitFrame.size)
        super.init(frame: CGRect(origin: .zero, size: frozen.descriptor.appKitFrame.size))
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let dark = NSBezierPath(rect: bounds)
        let focus = selection ?? highlight
        if let focus, !focus.isEmpty { dark.appendRect(focus) }
        dark.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.35).setFill()
        dark.fill()
        if crosshair, let point = current ?? (selection == nil ? cursor : nil) {
            let guide = NSBezierPath()
            guide.move(to: CGPoint(x: bounds.minX, y: point.y))
            guide.line(to: CGPoint(x: bounds.maxX, y: point.y))
            guide.move(to: CGPoint(x: point.x, y: bounds.minY))
            guide.line(to: CGPoint(x: point.x, y: bounds.maxY))
            NSColor.white.withAlphaComponent(0.55).setStroke()
            guide.lineWidth = 1 / frozen.scale
            guide.stroke()
        }
        guard let focus, !focus.isEmpty else { return }

        let width = 1 / frozen.descriptor.backingScaleFactor
        NSColor(SilkTheme.seam).setStroke()
        let outline = NSBezierPath(rect: focus.insetBy(dx: width / 2, dy: width / 2))
        outline.lineWidth = width
        outline.stroke()

        let pixels = pixelSelection(for: focus)?.pixelRect ?? .zero
        let label = "\(Int(pixels.width)) × \(Int(pixels.height)) px" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = label.size(withAttributes: attrs)
        let badge = CGRect(x: min(max(focus.minX, 4), bounds.maxX - size.width - 18),
                           y: max(4, focus.minY - size.height - 14), width: size.width + 14, height: size.height + 8)
        NSColor.black.withAlphaComponent(0.82).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
        label.draw(at: CGPoint(x: badge.minX + 7, y: badge.minY + 4), withAttributes: attrs)
    }

    func pixelSelection(for rect: CGRect) -> DisplayRect? {
        let display = frozen.descriptor
        return ScreenGeometry.selection(ScreenGeometry.localToGlobal(rect, display: display),
                                        displays: [display], startingDisplayID: display.displayID,
                                        pointPixelScales: [display.displayID: frozen.scale])
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseMoved(with event: NSEvent) { cursor = point(event); onHover?(cursor) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { cursor = nil; onHover?(nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let location = point(event)
        if event.clickCount == 2, selection?.contains(location) == true {
            onDeliver?(doubleClickDelivery)
            return
        }
        // Preserve the confirmed region while waiting to distinguish a double-click from a new drag.
        start = location
        current = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = point(event)
        if current == nil {
            guard hypot(end.x - start.x, end.y - start.y) >= 3 else { return }
            onStart?()
        }
        current = end
        updateDrag(square: event.modifierFlags.contains(.shift))
    }

    override func flagsChanged(with event: NSEvent) {
        updateDrag(square: event.modifierFlags.contains(.shift))
    }

    private func updateDrag(square: Bool) {
        guard let start, let current else { return }
        selection = CaptureSelection.drag(from: start, to: current, within: bounds, square: square)
    }

    override func mouseUp(with event: NSEvent) {
        guard let start else { return }
        defer { self.start = nil; current = nil }
        if current != nil {
            updateDrag(square: event.modifierFlags.contains(.shift))
            if let selection, !selection.isEmpty {
                if !directOCR { showToolbar() }
                onConfirm?()
            } else {
                selection = nil
            }
        } else if selection == nil {
            onClick?(start)
        }
    }

    override func keyDown(with event: NSEvent) {
        if canvas?.handleKey(event) == true { return }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 53: onCancel?()
        case 36, 76: onDeliver?(.copy)
        case 123: nudge(dx: -step, dy: 0)
        case 124: nudge(dx: step, dy: 0)
        case 125: nudge(dx: 0, dy: step)
        case 126: nudge(dx: 0, dy: -step)
        default:
            if !directOCR, selection != nil, event.charactersIgnoringModifiers?.lowercased() == "s",
               event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                onDeliver?(.scroll)
                return
            }
            if event.modifierFlags.contains(.command) {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c": onDeliver?(.copy)
                case "s": onDeliver?(.save)
                default: break
                }
            }
        }
    }

    func resetSelection() {
        selection = nil
        highlight = nil
        canvas?.removeFromSuperview()
        canvas = nil
        toolbar?.removeFromSuperview()
        toolbar = nil
    }

    private func nudge(dx: CGFloat, dy: CGFloat) {
        guard let selection, toolbar != nil else { return }
        self.selection = CaptureSelection.nudge(selection, dx: dx, dy: dy, within: bounds)
        if let selection = self.selection, let pixels = pixelSelection(for: selection)?.pixelRect,
           let image = frozen.image.cropping(to: pixels) {
            canvas?.frame = selection
            canvas?.replaceBase(image)
        }
        positionToolbar()
    }

    private func showToolbar() {
        guard let selection, let pixels = pixelSelection(for: selection)?.pixelRect,
              let image = frozen.image.cropping(to: pixels) else { return }
        toolbar?.removeFromSuperview()
        canvas?.removeFromSuperview()
        let canvas = MarkupCanvasView(image: image, frame: selection)
        canvas.wantsLayer = true
        canvas.layer?.borderColor = NSColor(SilkTheme.seam).cgColor
        canvas.layer?.borderWidth = 1 / frozen.descriptor.backingScaleFactor
        canvas.doubleClickDelivery = doubleClickDelivery
        canvas.onAction = { [weak self] in self?.onDeliver?($0) }
        canvas.onCancel = { [weak self] in self?.onCancel?() }
        addSubview(canvas)
        self.canvas = canvas
        let view = NSHostingView(rootView: MarkupToolbar(canvas: canvas, action: { [weak self] in
            self?.onDeliver?($0)
        }, allowsScroll: true, cancel: { [weak self] in self?.onCancel?() }))
        view.frame.size = view.fittingSize
        addSubview(view)
        toolbar = view
        positionToolbar()
    }

    private func positionToolbar() {
        guard let toolbar, let selection else { return }
        let size = toolbar.frame.size
        toolbar.frame.origin = CGPoint(
            x: min(max(8, selection.midX - size.width / 2), bounds.maxX - size.width - 8),
            y: selection.maxY + size.height + 16 <= bounds.maxY ? selection.maxY + 8
                : max(8, selection.minY - size.height - 8)
        )
    }
}
