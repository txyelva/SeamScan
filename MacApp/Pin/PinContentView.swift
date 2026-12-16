import AppKit

final class PinContentView: ThumbnailDragView.DragImage {
    var onToggleCollapsed: (() -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    var clickThrough = false { didSet { needsDisplay = true } }
    private var grab: CGPoint?
    private var exporting = false

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        if event.clickCount == 2 {
            onToggleCollapsed?()
            return
        }
        exporting = event.modifierFlags.contains(.command)
        grab = event.locationInWindow
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if exporting {
            super.mouseDragged(with: event)
        } else if let window, let grab {
            let cursor = NSEvent.mouseLocation
            window.setFrameOrigin(CGPoint(x: cursor.x - grab.x, y: cursor.y - grab.y))
        }
    }

    override func mouseUp(with event: NSEvent) {
        exporting = false
        grab = nil
    }

    override func scrollWheel(with event: NSEvent) { onScroll?(event) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard clickThrough else { return }
        let border = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.systemOrange.setStroke()
        border.stroke()
    }
}
