import Foundation

public struct PinState: Sendable {
    public struct Pin: Identifiable, Sendable {
        public let id: UUID
        public fileprivate(set) var scale: CGFloat = 1
        public fileprivate(set) var opacity: CGFloat = 1
        public fileprivate(set) var isCollapsed = false
        public fileprivate(set) var isClickThrough = false

        public func size(for original: CGSize) -> CGSize {
            let factor = isCollapsed ? 64 / max(original.width, original.height, 1) : scale
            return CGSize(width: original.width * factor, height: original.height * factor)
        }
    }

    public private(set) var pins: [Pin] = []
    public private(set) var isHidden = false
    public var hasClickThrough: Bool { pins.contains(where: \.isClickThrough) }

    public init() {}

    @discardableResult public mutating func add() -> UUID {
        let id = UUID()
        pins.append(Pin(id: id))
        isHidden = false
        return id
    }

    public mutating func remove(_ id: UUID) { pins.removeAll { $0.id == id } }
    public mutating func toggleHidden() { isHidden.toggle() }

    public mutating func setScale(_ scale: CGFloat, for id: UUID) {
        guard scale.isFinite, let index = index(of: id) else { return }
        pins[index].scale = min(8, max(0.1, scale))
    }

    public mutating func setOpacity(_ opacity: CGFloat, for id: UUID) {
        guard opacity.isFinite, let index = index(of: id) else { return }
        pins[index].opacity = min(1, max(0.2, opacity))
    }

    public mutating func toggleCollapsed(_ id: UUID) {
        guard let index = index(of: id) else { return }
        pins[index].isCollapsed.toggle()
    }

    public mutating func enableClickThrough(_ id: UUID) {
        guard let index = index(of: id) else { return }
        pins[index].isClickThrough = true
    }

    public mutating func clearClickThrough() {
        for index in pins.indices { pins[index].isClickThrough = false }
    }

    private func index(of id: UUID) -> Int? { pins.firstIndex { $0.id == id } }
}
