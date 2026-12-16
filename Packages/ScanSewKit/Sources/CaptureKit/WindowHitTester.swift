#if os(macOS)
import CoreGraphics

public struct CaptureWindow: Equatable, Sendable {
    public let id: CGWindowID
    public let ownerPID: Int32?
    public let frame: CGRect
    public let layer: Int
    public let isOnScreen: Bool

    public init(id: CGWindowID, ownerPID: Int32?, frame: CGRect, layer: Int, isOnScreen: Bool) {
        self.id = id
        self.ownerPID = ownerPID
        self.frame = frame
        self.layer = layer
        self.isOnScreen = isOnScreen
    }
}

public struct WindowHitTester: Sendable {
    private let windows: [CaptureWindow]

    public init(windows: [CaptureWindow], ownPID: Int32, frontToBack: [CGWindowID]) {
        var positions: [CGWindowID: Int] = [:]
        for (index, id) in frontToBack.enumerated() where positions[id] == nil {
            positions[id] = index
        }
        self.windows = windows.filter {
            $0.layer == 0 && $0.isOnScreen && $0.ownerPID != ownPID && !$0.frame.isEmpty
        }.sorted { positions[$0.id, default: Int.max] < positions[$1.id, default: Int.max] }
    }

    public func window(at point: CGPoint) -> CaptureWindow? {
        windows.first { $0.frame.contains(point) }
    }
}
#endif
