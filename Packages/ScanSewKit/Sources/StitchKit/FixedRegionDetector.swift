import CoreGraphics

/// 找出截图中都一样的顶部和底部区域（状态栏、导航栏、输入框、标签栏）。
///
/// 【接口已冻结】见 AGENTS.md。算法说明见 docs/architecture.md §4.1。
public protocol FixedRegionDetecting: Sendable {
    /// `planes` 为同一台设备的截图灰度图，建议用原图分辨率（结果单位与输入一致）。
    func detect(in planes: [LumaPlane]) throws -> FixedRegions
}

extension FixedRegionDetecting {
    /// 便捷入口：直接传 CGImage。
    public func detect(in images: [CGImage]) throws -> FixedRegions {
        try detect(in: images.map { try LumaPlane($0) })
    }
}

/// 默认实现：相邻两张逐行比较，取各对结果的中位数。
///
/// - 用中位数而不是「所有图都相同」：第一张有大标题、后面收缩成小标题时，第一对的结果会偏小，中位数不受影响。
/// - 两张完全相同的图（没有滚动）不提供信息，跳过。
/// - 状态栏附近允许少量不同的行（跨分钟截图时间不同、电量变化）。
public struct RowSignatureFixedRegionDetector: FixedRegionDetecting {
    /// 两行被视为「相同」时，允许的平均像素差（0...255）。留一点余量给有损压缩。
    public var tolerance: Double = 3
    /// 顶栏、底栏各自最多占屏幕高度的比例。
    public var maximumFraction: Double = 0.35
    /// 顶部这一比例内允许夹杂不同的行（状态栏），底部同理（Home 指示条附近）。
    public var topGapZoneFraction: Double = 0.07
    public var bottomGapZoneFraction: Double = 0.02
    /// 一段连续相同的行至少要这么高（占屏高比例）才算固定区域。
    public var minimumStreakFraction: Double = 0.025

    public init() {}

    public func detect(in planes: [LumaPlane]) throws -> FixedRegions {
        guard planes.count >= 2 else { return .none }
        guard planes.allSatisfy({ $0.width == planes[0].width }) else { throw StitchError.mismatchedWidths }

        var tops: [Int] = [], bottoms: [Int] = []
        for (upper, lower) in zip(planes, planes.dropFirst()) {
            let height = min(upper.height, lower.height)
            let maxRun = Int(Double(height) * maximumFraction)
            let top = run(upper, lower, height: height, fromTop: true, maxRun: maxRun,
                          gapZone: Int(Double(height) * topGapZoneFraction))
            let bottom = run(upper, lower, height: height, fromTop: false, maxRun: maxRun,
                             gapZone: Int(Double(height) * bottomGapZoneFraction))
            // 两张几乎相同（没滚动），这一对不提供固定区域的信息
            if top >= maxRun && bottom >= maxRun { continue }
            tops.append(top)
            bottoms.append(bottom)
        }
        guard !tops.isEmpty else { return .none }
        let minHeight = planes.map(\.height).min()!
        var result = FixedRegions(top: Self.lowerMedian(tops), bottom: Self.lowerMedian(bottoms))
        // 可滚动区域至少保留屏高的 1/4，否则视为检测失败
        if result.top + result.bottom > minHeight * 3 / 4 { result = .none }
        return result
    }

    /// 从顶部（或底部）算起的固定区域高度。
    ///
    /// 逐行比较，把连续相同的行看作一段。只有长度 ≥ `minimumStreak` 的段才算数，
    /// 防止内容区里碰巧相同的空白行（行间距）被当成固定区域。
    /// gapZone 内允许出现不同的行（状态栏时间），超出 gapZone 后遇到第一处不同即停止。
    private func run(_ a: LumaPlane, _ b: LumaPlane, height: Int, fromTop: Bool, maxRun: Int, gapZone: Int) -> Int {
        let minimumStreak = max(3, Int(Double(height) * minimumStreakFraction))
        var matched = 0
        var streakStart = 0
        var i = 0
        while i < maxRun {
            let ya = fromTop ? i : a.height - 1 - i
            let yb = fromTop ? i : b.height - 1 - i
            if a.rowDifference(ya, b, yb, limit: tolerance) > tolerance {
                if i - streakStart >= minimumStreak { matched = i }
                if i >= gapZone { return matched }
                streakStart = i + 1
            }
            i += 1
        }
        if i - streakStart >= minimumStreak { matched = i }
        return matched
    }

    static func lowerMedian(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        return sorted[(sorted.count - 1) / 2]
    }
}
