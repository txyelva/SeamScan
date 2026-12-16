import CoreGraphics
import Foundation

/// Fits the edges independently so shortened lines and paragraph indents on one side
/// do not bias the fit on the other. Coordinates use the caller's vertical axis.
struct BodyMargins {
    struct Edge {
        let x: CGFloat
        let slope: CGFloat
    }

    let left: Edge
    let right: Edge
    let centerY: CGFloat
    let minY: CGFloat
    let maxY: CGFloat
    let lineHeight: CGFloat

    init?(boxes: [CGRect], candidates: [Int], canvas: CGSize) {
        let width = Self.quantile(candidates.map { boxes[$0].width }, 0.8)
        let rows = candidates.map { boxes[$0] }.filter { $0.width >= width * 0.86 }
        guard rows.count >= 3 else { return nil }
        let height = Self.quantile(rows.map(\.height), 0.5)
        let full = rows.filter { (height * 0.65 ... height * 1.4).contains($0.height) }
        guard full.count >= 3, let low = full.map(\.midY).min(), let high = full.map(\.midY).max(),
              high - low >= height * 2 else { return nil }
        let center = (low + high) / 2
        guard let left = Self.fit(full, ordinate: \.minX, center: center, height: height),
              let right = Self.fit(full, ordinate: \.maxX, center: center, height: height),
              right.x - left.x >= canvas.width * 0.3 else { return nil }
        self.left = left
        self.right = right
        centerY = center
        minY = low
        maxY = high
        lineHeight = height
    }

    private static func fit(_ rows: [CGRect], ordinate: KeyPath<CGRect, CGFloat>,
                            center: CGFloat, height: CGFloat) -> Edge? {
        let points = rows.map { CGPoint(x: $0[keyPath: ordinate], y: $0.midY - center) }
        var best: [CGPoint] = []
        var error = CGFloat.infinity
        for (index, a) in points.enumerated() {
            for b in points.dropFirst(index + 1) where abs(a.y - b.y) >= height * 1.8 {
                let slope = (b.x - a.x) / (b.y - a.y)
                guard abs(slope) <= 0.15 else { continue }
                let offsets = points.map { abs($0.x - (a.x + slope * ($0.y - a.y))) }
                let indices = offsets.indices.filter { offsets[$0] <= height * 0.28 }
                let total = indices.reduce(CGFloat.zero) { $0 + offsets[$1] }
                if indices.count > best.count || (indices.count == best.count && total < error) {
                    best = indices.map { points[$0] }
                    error = total
                }
            }
        }
        guard best.count >= max(3, (points.count + 1) / 2),
              let first = best.map(\.y).min(), let last = best.map(\.y).max(),
              last - first >= height * 2 else { return nil }
        let x = best.reduce(CGFloat.zero) { $0 + $1.x } / CGFloat(best.count)
        let y = best.reduce(CGFloat.zero) { $0 + $1.y } / CGFloat(best.count)
        let variance = best.reduce(CGFloat.zero) { $0 + pow($1.y - y, 2) }
        let slope = best.reduce(CGFloat.zero) { $0 + ($1.y - y) * ($1.x - x) } / variance
        return Edge(x: x - slope * y, slope: slope)
    }

    static func quantile(_ values: [CGFloat], _ fraction: CGFloat) -> CGFloat {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[Int((CGFloat(sorted.count - 1) * fraction).rounded())]
    }
}
