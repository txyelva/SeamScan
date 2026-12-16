import AppKit

final class PinPanel: NSPanel {
    var onMoveBy: ((CGFloat, CGFloat) -> Void)?

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        hasShadow = true
        isMovableByWindowBackground = true
    }

    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: onMoveBy?(-step, 0)
        case 124: onMoveBy?(step, 0)
        case 125: onMoveBy?(0, -step)
        case 126: onMoveBy?(0, step)
        default: super.keyDown(with: event)
        }
    }
}
