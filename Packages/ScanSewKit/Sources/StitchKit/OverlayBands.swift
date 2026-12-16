import Foundation

/// 悬浮 / 半透明条（M1-overlay-bar）。
///
/// iOS 26 的悬浮标签栏（Liquid Glass）、悬浮按钮、底部广告条、顶部的滚动边缘模糊都压在内容上：
/// 每张截图里位置不变，但下面透出的内容随滚动变化，逐像素比较时每张都不一样，
/// 所以 `RowSignatureFixedRegionDetector` 不把它们当固定栏（阈值冻结，也不该放宽：它们确实不是固定的像素）。
/// 结果是上一张底部的栏被当成内容拼进长图中间。
///
/// 这里换一个角度识别：已知两张图之间的滚动距离后，同一段内容在上一张、下一张里都能看到。
/// 上一张底部、下一张顶部有哪些行与对方看到的同一段内容对不上，这些行就被栏遮住或被透出效果改变了。
/// 把这些行并入固定区域：拼缝只在干净的内容里选；第一张的顶栏留在长图最上面，
/// 最后一张的底栏留在最下面，和现有固定栏的口径一致。
enum OverlayBands {
    /// 栏最多占屏高的比例（顶、底各自）。iOS 26 带搜索框的导航栏约 0.2，悬浮标签栏约 0.1
    static let zoneFraction = 0.25
    /// 一行与对方同一段内容的平均像素差超过这个值，认为被遮住（与候选验证「完全一致」的标准相同）
    static let mismatchThreshold = 1.0
    /// 两张图中间（两侧栏区之外）可比较的行里，至少这么多比例完全一致，才相信这次的滚动距离
    static let minimumInteriorMatch = 0.97
    /// 中间可比较的行至少这么多，才做判断
    static let minimumInteriorRows = 24
    /// 测出的栏比冻结检测器的固定区域多出这么多（屏高比例）才采用，避免一两行噪声改变原有结果
    static let minimumExtraFraction = 0.008
    /// 按形状比较时，栏的边缘至少连续这么多行对不上
    static let tolerantRun = 3

    struct Measurement: Equatable {
        /// 下一张顶部被遮住的行数（从第 0 行算起），nil 表示这对图量不出来
        var top: Int?
        /// 上一张底部被遮住的行数（从最后一行算起）
        var bottom: Int?
        /// 汇总时顶栏不能超过这一行：这对图的干净重叠从这里开始（`CleanBandSearch`），再大就把唯一的重叠裁掉了
        var keepTop: Int? = nil
        /// 汇总时底栏不能超过这么多行
        var keepBottom: Int? = nil
    }

    /// 用已知的像素位移 `shift`（下一张第 y 行 = 上一张第 y + shift 行）量出两侧被遮住的行数。
    /// 先逐像素比较；中间对不上时再按「形状一致」（`RowSimilarity`）比较一次：
    /// 屏幕固定的渐变背景透过半透明卡片，同一内容在不同位置亮度不同，逐像素永远对不上（固定背景样本实测）。
    static func measure(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, shift: Int) -> Measurement? {
        measure(upper: upper, lower: lower, fixed: fixed, shift: shift, tolerant: false)
            ?? measure(upper: upper, lower: lower, fixed: fixed, shift: shift, tolerant: true)
    }

    static func measure(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, shift: Int, tolerant: Bool) -> Measurement? {
        let height = min(upper.height, lower.height)
        guard shift >= 0, shift < height, upper.width == lower.width else { return nil }
        let zone = Int(Double(height) * zoneFraction)
        let columns = 0..<(upper.width - Int(Double(upper.width) * CandidateVerifier.scrollIndicatorFraction))
        func differs(upperY: Int, lowerY: Int) -> Bool {
            guard upper.rowDifference(upperY, lower, lowerY, columns: columns) > mismatchThreshold else { return false }
            guard tolerant else { return true }
            return RowSimilarity.compare(upper, upperY, lower, lowerY, columns: columns) == .different
        }
        // 按形状比较时，卡片边缘、细线这类单独一行偶尔对不上（抗锯齿落在渐变上）；栏是连续的一片，
        // 所以栏的边缘要求从这一行起往屏幕边缘方向连续几行都对不上
        let run = tolerant ? tolerantRun : 1

        // 中间：两侧都在栏区之外的行，必须几乎全部一致，否则这个位移不可信（周期内容选错、动态内容）
        var interior = 0, interiorMatched = 0
        let interiorStart = max(zone, fixed.top)
        let interiorRange = interiorStart..<max(interiorStart, height - max(zone, fixed.bottom) - shift)
        if !interiorRange.isEmpty {
            for y in stride(from: interiorRange.lowerBound, to: interiorRange.upperBound, by: max(1, interiorRange.count / 200)) {
                interior += 1
                if !differs(upperY: y + shift, lowerY: y) { interiorMatched += 1 }
            }
        }
        guard interior >= minimumInteriorRows,
              Double(interiorMatched) / Double(interior) >= minimumInteriorMatch else { return nil }

        // 上一张底部：第 y 行对应下一张第 y - shift 行。对应行落在下一张的顶部栏区时那一行本身可能被遮，不计入。
        // 可比较的行是栏区的一段后缀；最高的对不上的行就在后缀起点时，栏可能还往上延伸，量不出来
        var bottom: Int?
        let bottomStart = max(fixed.top, height - zone)
        let bottomRows = bottomStart..<max(bottomStart, height - fixed.bottom)
        let comparableBottom = bottomRows.filter { $0 - shift >= max(zone, fixed.top) }
        if let first = comparableBottom.first {
            let highest = comparableBottom.first { y in
                (0..<run).allSatisfy { y + $0 >= height || differs(upperY: y + $0, lowerY: y + $0 - shift) }
            }
            if highest != first || first == bottomRows.lowerBound {
                bottom = highest.map { height - $0 } ?? fixed.bottom
            }
        }

        // 下一张顶部：第 y 行对应上一张第 y + shift 行。对应行落在上一张的底部栏区时不计入
        var top: Int?
        let topRows = fixed.top..<max(fixed.top, min(zone, height - fixed.bottom))
        let comparableTop = topRows.filter { $0 + shift < height - max(zone, fixed.bottom) }
        if let last = comparableTop.last {
            let lowest = comparableTop.last { y in
                (0..<run).allSatisfy { y - $0 < 0 || differs(upperY: y - $0 + shift, lowerY: y - $0) }
            }
            if lowest != last || last == topRows.upperBound - 1 {
                top = lowest.map { $0 + 1 } ?? fixed.top
            }
        }
        return Measurement(top: top, bottom: bottom)
    }

    /// 汇总各对图的测量。栏在每张截图里都在同一位置，取各对结果的上中位数（只有两对时取较大的，宁可多避开一点栏）。
    /// 没有比冻结检测器多出有意义的行数时返回 nil，保持原有结果不变。
    static func combine(_ measurements: [Measurement], fixed: FixedRegions, height: Int) -> FixedRegions? {
        func upperMedian(_ values: [Int]) -> Int? {
            let sorted = values.sorted()
            return sorted.isEmpty ? nil : sorted[sorted.count / 2]
        }
        let minimumExtra = max(2, Int(Double(height) * minimumExtraFraction))
        // 某对图只在很窄的一段干净带里重叠时（大幅滑动），别的图量出的较大栏不能盖住这段，否则这对图就没有重叠了
        let topCap = measurements.compactMap(\.keepTop).min() ?? .max
        let bottomCap = measurements.compactMap(\.keepBottom).min() ?? .max
        var result = fixed
        if let top = upperMedian(measurements.compactMap(\.top)).map({ min($0, topCap) }), top - fixed.top >= minimumExtra {
            result.top = top
        }
        if let bottom = upperMedian(measurements.compactMap(\.bottom)).map({ min($0, bottomCap) }), bottom - fixed.bottom >= minimumExtra {
            result.bottom = bottom
        }
        guard result != fixed, result.top + result.bottom < height / 2 else { return nil }
        return result
    }

    /// 现有结果（按冻结检测器的固定区域）是否需要改用测出的栏：
    /// 有拼缝拿不准（栏可能搅乱了重叠检测），或者按默认拼缝位置，非最后一张的底部栏、非第一张的顶部栏会进入长图。
    static func needsBands(_ analysis: StitchAnalysis, bands: FixedRegions, lowConfidenceThreshold: Double) -> Bool {
        if analysis.overlaps.contains(where: { $0.confidence < lowConfidenceThreshold }) { return true }
        guard let plan = try? StitchPlanner.makePlan(analysis, lowConfidenceThreshold: lowConfidenceThreshold) else { return true }
        let last = analysis.imageSizes.count - 1
        return plan.segments.contains { segment in
            let height = analysis.imageSizes[segment.sourceIndex].height
            let intoBottom = segment.sourceIndex < last && segment.sourceRect.maxY > height - Double(bands.bottom)
            let intoTop = segment.sourceIndex > 0 && segment.sourceRect.minY < Double(bands.top)
            return intoBottom || intoTop
        }
    }

    /// 避开栏后的结果是否比原来好：至少一条拼缝可信，且可信的拼缝不比原来少。
    static func confirms(_ banded: [OverlapResult], over firstPass: [OverlapResult], lowConfidenceThreshold: Double) -> Bool {
        let trusted = banded.filter { $0.confidence >= lowConfidenceThreshold }.count
        return trusted >= max(1, firstPass.filter { $0.confidence >= lowConfidenceThreshold }.count)
    }

    /// 避开栏后重新计算的拼缝仍然拿不准（标橙）时，和第一轮的结果比，取偏移较大的那个（宁可重复，不丢内容）。
    /// 避开栏后真实重叠可能只剩几十行，周期内容会让一个错开整数个周期的位置「完美吻合」，偏移偏小就会丢行；
    /// 第一轮在这里通常是保留整屏。可信的结果直接采用。
    static func saferOf(_ overlap: OverlapResult, firstPass: OverlapResult, upperScroll: Int,
                        lowConfidenceThreshold: Double) -> OverlapResult {
        guard overlap.confidence < lowConfidenceThreshold else { return overlap }
        let earlier = min(firstPass.offset, upperScroll)
        guard earlier > overlap.offset else { return overlap }
        return OverlapResult(offset: earlier, confidence: earlier == upperScroll ? 0 : min(overlap.confidence, firstPass.confidence))
    }
}
