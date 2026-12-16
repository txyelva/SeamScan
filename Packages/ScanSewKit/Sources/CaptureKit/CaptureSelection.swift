#if os(macOS)
import CoreGraphics

public enum CapturePhase: Sendable {
    case idle, freezing, selecting, confirming, delivering

    public func allows(_ next: Self) -> Bool {
        switch (self, next) {
        case (.idle, .freezing), (.freezing, .selecting), (.selecting, .confirming),
             (.confirming, .delivering), (.confirming, .selecting), (_, .idle): true
        default: false
        }
    }
}

public enum CaptureSelection {
    public static func drag(from start: CGPoint, to end: CGPoint, within bounds: CGRect,
                            square: Bool) -> CGRect {
        let x = min(max(end.x, bounds.minX), bounds.maxX) - start.x
        let y = min(max(end.y, bounds.minY), bounds.maxY) - start.y
        let side = min(abs(x), abs(y))
        let dx = square ? (x < 0 ? -side : side) : x
        let dy = square ? (y < 0 ? -side : side) : y
        return CGRect(x: start.x, y: start.y, width: dx, height: dy).standardized
    }

    public static func nudge(_ rect: CGRect, dx: CGFloat, dy: CGFloat, within bounds: CGRect) -> CGRect {
        CGRect(x: min(max(rect.minX + dx, bounds.minX), bounds.maxX - rect.width),
               y: min(max(rect.minY + dy, bounds.minY), bounds.maxY - rect.height),
               width: rect.width, height: rect.height)
    }
}
#endif
