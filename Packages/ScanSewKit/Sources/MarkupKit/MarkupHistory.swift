import CoreGraphics

public struct MarkupHistory: Sendable {
    public private(set) var items: [MarkupItem]
    private var past: [[MarkupItem]] = []
    private var future: [[MarkupItem]] = []

    public init(items: [MarkupItem] = []) { self.items = items }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    public var nextCounter: Int {
        (items.compactMap { item -> Int? in
            guard case let .counter(_, number, _, _) = item else { return nil }
            return number
        }.max() ?? 0) + 1
    }

    public mutating func apply(_ updated: [MarkupItem]) {
        guard items != updated else { return }
        past.append(items)
        items = updated
        future.removeAll()
    }

    public mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(items)
        items = previous
    }

    public mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(items)
        items = next
    }
}

public struct MarkupCoordinates: Sendable {
    public let frame: CGRect
    public let pixels: CGSize

    public init(frame: CGRect, pixels: CGSize) {
        self.frame = frame
        self.pixels = pixels
    }

    public func imagePoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - frame.minX) * pixels.width / frame.width,
                y: (point.y - frame.minY) * pixels.height / frame.height)
    }
}

public extension MarkupItem {
    func moved(dx: CGFloat, dy: CGFloat) -> Self {
        func shift(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + dx, y: point.y + dy) }
        return switch self {
        case let .rect(box, color, width): .rect(bounds: box.offsetBy(dx: dx, dy: dy), color: color, lineWidth: width)
        case let .arrow(start, end, color, width): .arrow(start: shift(start), end: shift(end), color: color, lineWidth: width)
        case let .text(origin, text, color, size): .text(origin: shift(origin), text: text, color: color, fontSize: size)
        case let .counter(center, number, color, radius): .counter(center: shift(center), number: number, color: color, radius: radius)
        case let .mosaic(points, radius): .mosaic(points: points.map(shift), radius: radius)
        case let .highlight(box, color): .highlight(bounds: box.offsetBy(dx: dx, dy: dy), color: color)
        }
    }

    func hits(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        func distance(to start: CGPoint, _ end: CGPoint) -> CGFloat {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = dx * dx + dy * dy
            let t = length == 0 ? 0 : min(1, max(0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / length))
            return hypot(point.x - start.x - t * dx, point.y - start.y - t * dy)
        }
        switch self {
        case let .rect(box, _, width):
            let inset = tolerance + width / 2
            return box.insetBy(dx: -inset, dy: -inset).contains(point)
                && (box.width <= 2 * inset || box.height <= 2 * inset || !box.insetBy(dx: inset, dy: inset).contains(point))
        case let .arrow(start, end, _, width):
            return distance(to: start, end) <= tolerance + width
        case let .text(origin, text, _, size):
            let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
            return CGRect(origin: origin, size: CGSize(width: CGFloat(rows.map(\.count).max() ?? 0) * size + 8,
                                                      height: (size + 8) * CGFloat(rows.count))).contains(point)
        case let .counter(center, _, _, radius):
            return distance(to: center, center) <= radius + tolerance
        case let .mosaic(points, radius):
            let ends = Array(points.dropFirst()) + Array(points.suffix(1))
            return zip(points, ends).contains { distance(to: $0, $1) <= radius + tolerance }
        case let .highlight(box, _):
            return box.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
    }
}
