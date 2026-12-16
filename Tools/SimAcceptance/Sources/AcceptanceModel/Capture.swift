import Foundation

public struct AcceptanceCapture: Codable {
    public let group: String
    public let frames: [Frame]

    public init(group: String, frames: [Frame]) {
        self.group = group
        self.frames = frames
    }

    public struct Frame: Codable {
        public let image: String
        public let pointsWide: Double
        public let viewportTop: Double
        public let viewportBottom: Double
        public let anchors: [Anchor]
        public let contentOrigin: Double?
        public let overshoot: Double?
        /// 压在内容上的悬浮栏（如 iOS 26 的标签栏、导航栏）在屏幕上的位置，单位 pt。旧采集没有这一项。
        public let overlays: [Anchor]?

        public init(image: String, pointsWide: Double, viewportTop: Double, viewportBottom: Double,
                    anchors: [Anchor], contentOrigin: Double?, overshoot: Double? = nil, overlays: [Anchor]? = nil) {
            self.image = image
            self.pointsWide = pointsWide
            self.viewportTop = viewportTop
            self.viewportBottom = viewportBottom
            self.anchors = anchors
            self.contentOrigin = contentOrigin
            self.overshoot = overshoot
            self.overlays = overlays
        }
    }

    public struct Anchor: Codable {
        public let key: String
        public let minY: Double
        public let maxY: Double

        public init(key: String, minY: Double, maxY: Double) {
            self.key = key
            self.minY = minY
            self.maxY = maxY
        }
    }
}

/// Compares matched, independently observed rows in source pixels.
public func measureDisplacement(
    _ before: AcceptanceCapture.Frame, _ after: AcceptanceCapture.Frame, scale: Double, pixelTolerance: Int
) -> (expected: Int?, count: Int) {
    if let beforeOrigin = before.contentOrigin, let afterOrigin = after.contentOrigin {
        return (Int(((beforeOrigin - afterOrigin) * scale).rounded()), 0)
    }
    let first = Dictionary(grouping: before.anchors, by: \.key)
    let second = Dictionary(grouping: after.anchors, by: \.key)
    let shifts = first.compactMap { key, candidates -> Double? in
        guard candidates.count == 1, let next = second[key], next.count == 1,
              abs(candidates[0].maxY - candidates[0].minY - (next[0].maxY - next[0].minY)) <= 1.0
        else { return nil }
        return (candidates[0].minY - next[0].minY) * scale
    }.sorted()
    guard shifts.count >= 2, let low = shifts.first, let high = shifts.last,
          high - low <= Double(pixelTolerance) else { return (nil, shifts.count) }
    return (Int(shifts[shifts.count / 2].rounded()), shifts.count)
}
