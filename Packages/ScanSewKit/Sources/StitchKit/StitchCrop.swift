import CoreGraphics

/// 从拼接画布的首尾裁掉指定像素行，同时保留至少一行。
public struct StitchCrop: Equatable, Sendable {
    public var top: Int
    public var bottom: Int

    public init(top: Int = 0, bottom: Int = 0) {
        self.top = top
        self.bottom = bottom
    }

    public func clamped(to height: Int) -> Self {
        guard height > 0 else { return Self() }
        let top = min(max(top, 0), height - 1)
        return Self(top: top, bottom: min(max(bottom, 0), height - top - 1))
    }

    public func apply(to plan: StitchPlan) -> StitchPlan {
        let height = Int(plan.canvasSize.height)
        let crop = clamped(to: height)
        guard crop.top > 0 || crop.bottom > 0 else { return plan }
        let rows = crop.top..<(height - crop.bottom)
        var cropped = StitchPlanRegion.rows(rows, of: plan)
        cropped.seams = plan.seams.compactMap { seam in
            guard seam.canvasY > rows.lowerBound, seam.canvasY < rows.upperBound else { return nil }
            var shifted = seam
            shifted.canvasY -= rows.lowerBound
            return shifted
        }
        cropped.fixedRegions = FixedRegions(
            top: max(0, min(rows.upperBound, plan.fixedRegions.top) - rows.lowerBound),
            bottom: max(0, rows.upperBound - max(rows.lowerBound, height - plan.fixedRegions.bottom))
        )
        return cropped
    }
}

/// 把画布的一段转成可以独立渲染的方案。图块和切片不包含拼缝手柄。
public enum StitchPlanRegion {
    public static func rows(_ rows: Range<Int>, of plan: StitchPlan) -> StitchPlan {
        let segments = plan.segments.compactMap { segment -> StitchSegment? in
            let start = max(rows.lowerBound, segment.destinationY)
            let end = min(rows.upperBound, segment.destinationY + Int(segment.sourceRect.height))
            guard start < end else { return nil }
            var rect = segment.sourceRect
            rect.origin.y += CGFloat(start - segment.destinationY)
            rect.size.height = CGFloat(end - start)
            return StitchSegment(sourceIndex: segment.sourceIndex, sourceRect: rect, destinationY: start - rows.lowerBound)
        }
        var region = StitchPlan(
            canvasSize: CGSize(width: plan.canvasSize.width, height: CGFloat(rows.count)),
            fixedRegions: .none, segments: segments, seams: [],
            railPatches: plan.railPatches.compactMap { $0.clipped(to: rows) }
        )
        region.inputGeometry = plan.inputGeometry
        return region
    }
}
