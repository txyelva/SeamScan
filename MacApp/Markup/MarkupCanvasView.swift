import AppKit
import MarkupKit
import Combine

final class MarkupCanvasView: NSView, ObservableObject, NSTextFieldDelegate {
    private var base: CGImage
    private var preview: CGImage?
    private var previewTask: Task<Void, Never>?
    private var history = MarkupHistory()
    @Published private(set) var tool: MarkupTool?
    private var textField: NSTextField?
    private var textOrigin: CGPoint?
    private var selected: Int?
    private var start: CGPoint?
    private var points: [CGPoint] = []
    private var draft: [MarkupItem]?
    var lineWidth: CGFloat = 4
    var color = MarkupColor(red: 255, green: 105, blue: 42)
    var onAction: ((CaptureDelivery) -> Void)?
    var onCancel: (() -> Void)?

    var document: MarkupDocument { MarkupDocument(baseImage: base, items: history.items) }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(image: CGImage, frame: CGRect) {
        base = image
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    func replaceBase(_ image: CGImage) {
        base = image
        preview = nil
        refresh()
    }

    func select(_ tool: MarkupTool?) {
        finishText(commit: true)
        self.tool = tool
        selected = nil
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
    }

    func undo() {
        finishText(commit: true)
        history.undo()
        selected = nil
        refresh()
    }

    func redo() {
        finishText(commit: true)
        history.redo()
        selected = nil
        refresh()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: tool == nil ? .arrow : .crosshair) }

    override func draw(_ dirtyRect: NSRect) {
        NSImage(cgImage: preview ?? base, size: bounds.size)
            .draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func refresh() {
        previewTask?.cancel()
        let document = MarkupDocument(baseImage: base, items: draft ?? history.items)
        if document.items.isEmpty {
            preview = nil
            needsDisplay = true
            return
        }
        previewTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try MarkupRenderer().render(document) }
            let image = await withTaskCancellationHandler {
                try? await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self, let image else { return }
            self.preview = image
            self.needsDisplay = true
        }
    }

    private var pixelScale: CGFloat { CGFloat(base.width) / max(1, bounds.width) }

    private func point(_ event: NSEvent) -> CGPoint {
        let coordinates = MarkupCoordinates(frame: bounds, pixels: CGSize(width: base.width, height: base.height))
        let local = convert(event.locationInWindow, from: nil)
        return coordinates.imagePoint(CGPoint(x: min(max(0, local.x), bounds.width),
                                              y: min(max(0, local.y), bounds.height)))
    }

    var doubleClickDelivery = CaptureDelivery.copy

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        finishText(commit: true)
        let point = point(event)
        if tool == nil, event.clickCount == 2,
           !history.items.contains(where: { $0.hits(point, tolerance: 5 * pixelScale) }) {
            onAction?(doubleClickDelivery)
            return
        }
        start = point
        points = [point]
        selected = tool == nil ? history.items.lastIndex { $0.hits(point, tolerance: 5 * pixelScale) } : nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = point(event)
        if tool == .mosaic { points.append(end) }
        update(from: start, to: end)
    }

    override func mouseUp(with event: NSEvent) {
        guard let start else { return }
        defer {
            self.start = nil
            draft = nil
            points.removeAll()
            refresh()
        }
        if tool == .text {
            let width = min(240, max(1, bounds.width))
            let height = min(26, bounds.height)
            let location = convert(event.locationInWindow, from: nil)
            let box = CGRect(x: min(max(0, location.x), bounds.width - width),
                             y: min(max(0, location.y), bounds.height - height),
                             width: width, height: height)
            let field = NSTextField(frame: box)
            field.placeholderString = "输入标注文字"
            field.delegate = self
            textField = field
            textOrigin = start
            addSubview(field)
            window?.makeFirstResponder(field)
        } else {
            let end = point(event)
            if tool == .mosaic { points.append(end) }
            update(from: start, to: end)
            if let draft { history.apply(draft) }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)):
            finishText(commit: true)
        case #selector(cancelOperation(_:)):
            finishText(commit: false)
        default:
            return false
        }
        return true
    }

    func finishText(commit: Bool) {
        guard let field = textField, let origin = textOrigin else { return }
        let text = field.currentEditor()?.string ?? field.stringValue
        textField = nil
        textOrigin = nil
        if commit, !text.isEmpty {
            history.apply(history.items + [.text(origin: origin, text: text, color: color,
                                                 fontSize: max(14, lineWidth * 4) * pixelScale)])
            refresh()
        }
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
    }

    private func update(from start: CGPoint, to end: CGPoint) {
        let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                         width: abs(end.x - start.x), height: abs(end.y - start.y))
        let width = lineWidth * pixelScale
        var items = history.items
        switch tool {
        case .rect where !box.isEmpty: items.append(.rect(bounds: box, color: color, lineWidth: width))
        case .arrow where start != end: items.append(.arrow(start: start, end: end, color: color, lineWidth: width))
        case .counter: items.append(.counter(center: end, number: history.nextCounter, color: color, radius: max(12 * pixelScale, width * 2)))
        case .mosaic: items.append(.mosaic(points: points, radius: max(8 * pixelScale, width * 3)))
        case .highlight:
            let strip = CGRect(x: box.minX, y: box.minY - width, width: box.width, height: max(box.height, width * 3))
            let ink = color == MarkupColor(red: 255, green: 105, blue: 42)
                ? MarkupColor(red: 255, green: 226, blue: 30) : color
            if !strip.isEmpty { items.append(.highlight(bounds: strip, color: ink)) }
        case nil:
            if let selected { items[selected] = items[selected].moved(dx: end.x - start.x, dy: end.y - start.y) }
        default: break
        }
        draft = items
        refresh()
    }

    override func scrollWheel(with event: NSEvent) {
        lineWidth = min(32, max(1, lineWidth + event.scrollingDeltaY * 0.12))
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 { onCancel?(); return true }
        if event.keyCode == 36 || event.keyCode == 76 { onAction?(.copy); return true }
        if event.keyCode == 51 || event.keyCode == 117 {
            if let selected {
                var items = history.items
                items.remove(at: selected)
                history.apply(items)
                self.selected = nil
                refresh()
            }
            return true
        }
        let key = event.charactersIgnoringModifiers?.uppercased() ?? ""
        if event.modifierFlags.contains(.command) {
            switch key {
            case "C": onAction?(.copy)
            case "S": onAction?(.save)
            case "Z":
                if event.modifierFlags.contains(.shift) { redo() } else { undo() }
            default: return false
            }
        } else if key == "T", UserDefaults.standard.bool(forKey: "capture.markupTPins") {
            onAction?(.pin)
        } else if let tool = MarkupTool(rawValue: ["1": "R", "2": "A", "3": "T", "4": "N", "5": "M", "6": "H"][key] ?? key) {
            select(tool)
        } else {
            switch key {
            case "V": select(nil)
            case "P": onAction?(.pin)
            case "O": onAction?(.ocr)
            default: return false
            }
        }
        return true
    }
}
