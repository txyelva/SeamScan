import CoreGraphics

/// 把长图切成多张，便于发朋友圈、微博等有单图高度限制的平台。
public enum ImageSlicer {
    /// 均分切片区域（y 轴向下）。最后一片可能较短。
    public static func sliceRects(canvasSize: CGSize, maxSliceHeight: Int) -> [CGRect] {
        let width = Int(canvasSize.width), height = Int(canvasSize.height)
        guard maxSliceHeight > 0, height > 0 else { return [] }
        let count = Int((Double(height) / Double(maxSliceHeight)).rounded(.up))
        let even = Int((Double(height) / Double(count)).rounded(.up))
        return stride(from: 0, to: height, by: even).map { y in
            CGRect(x: 0, y: y, width: width, height: min(even, height - y))
        }
    }

    /// 在均分切口附近寻找至少四行低细节区域。找不到空行时保留原切口。
    /// 只渲染候选切口附近的窄带，按画布原像素取样。
    public static func smartPlans(
        _ plan: StitchPlan, source: any StitchImageSource, maxSliceHeight: Int
    ) throws -> [StitchPlan] {
        let height = Int(plan.canvasSize.height)
        guard maxSliceHeight > 0, height > 0 else { return [] }
        guard height > maxSliceHeight else { return [plan] }

        let count = (height - 1) / maxSliceHeight + 1
        let evenHeight = (height - 1) / count + 1
        let window = max(4, min(160, evenHeight / 8))
        let renderer = CoreGraphicsStitchRenderer()
        var start = 0
        var parts: [StitchPlan] = []
        while height - start > maxSliceHeight {
            try Task.checkCancellation()
            let target = start + evenHeight
            let earliest = max(start + 1, target - window)
            let latest = min(start + maxSliceHeight, target + window)
            let band = max(0, earliest - 2)..<min(height, latest + 2)
            let plane = try LumaPlane(renderer.render(StitchPlanRegion.rows(band, of: plan), source: source))
            let blank = (0..<plane.height).map { plane.rowDetail($0) <= 0.8 }
            let cut = (earliest...latest).lazy.filter { y in
                let row = y - band.lowerBound
                guard row >= 2, row + 1 < blank.count else { return false }
                return blank[(row - 2)..<(row + 2)].allSatisfy { $0 }
            }.min { abs($0 - target) < abs($1 - target) } ?? target

            parts.append(StitchPlanRegion.rows(start..<cut, of: plan))
            start = cut
        }
        parts.append(StitchPlanRegion.rows(start..<height, of: plan))
        return parts
    }

    public static func slice(_ image: CGImage, maxSliceHeight: Int) -> [CGImage] {
        sliceRects(canvasSize: CGSize(width: image.width, height: image.height), maxSliceHeight: maxSliceHeight)
            .compactMap { image.cropping(to: $0) }
    }
}
