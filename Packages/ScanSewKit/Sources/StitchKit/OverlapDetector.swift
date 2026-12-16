import Accelerate
import CoreGraphics

/// 计算相邻两张截图的对齐偏移量（粗检测）。
///
/// 【接口已冻结】见 AGENTS.md。算法说明见 docs/architecture.md §4.2。
public protocol OverlapDetecting: Sendable {
    /// - Parameters:
    ///   - upper: 上一张（通常是缩小后的分析图）
    ///   - lower: 下一张（与 upper 同宽）
    ///   - fixed: 两张图共同的固定区域（与输入同一分辨率），比较时排除
    ///   - minimumOverlap: 重叠少于这么多行的候选不予考虑
    /// - Returns: 找不到可信的重叠时返回 `offset = 上一张可滚动区域高度`（即「不重叠，全部保留」），`confidence = 0`。
    ///   这样即使判断错误，也只会多出重复内容，不会丢内容。
    func detectOverlap(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, minimumOverlap: Int) throws -> OverlapResult
}

extension OverlapDetecting {
    /// 便捷入口：直接传 CGImage。
    public func detectOverlap(upper: CGImage, lower: CGImage, fixed: FixedRegions, minimumOverlap: Int) throws -> OverlapResult {
        try detectOverlap(upper: LumaPlane(upper), lower: LumaPlane(lower), fixed: fixed, minimumOverlap: minimumOverlap)
    }
}

/// 可选能力：给出多个候选偏移（分析图像素，按 cost 从好到差），供管线在原图上逐个验证。
/// 新增协议，不影响冻结的 `OverlapDetecting`。不实现它的检测器沿用单结果路径。
public protocol OverlapCandidateProviding: Sendable {
    func candidateOffsets(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, minimumOverlap: Int, limit: Int) throws -> [Int]
}

/// 默认实现：行签名 + 全偏移搜索 + 唯一性检验。
///
/// 1. 可滚动区域每行分成 `binCount` 段取平均亮度，得到行签名；同时标记「信息行」（有文字或图案，非纯色）。
/// 2. 对每个候选偏移，计算重叠部分签名差的总和，除以重叠中的信息行数，得到 cost。
///    纯色行彼此相等，不应拉低 cost，所以分母只算信息行。
/// 3. 取 cost 最小者；再找「最佳点所在低谷之外」的次优 cost。两者接近说明内容重复（列表、相同气泡），置信度降低。
public struct RowSignatureOverlapDetector: OverlapDetecting, OverlapCandidateProviding {
    public var binCount = 32
    /// 行内细节高于此值才算信息行（0...255 的平均相邻像素差）
    public var informativeDetail: Double = 1.0
    /// cost 不高于此值视为完美匹配
    public var goodCost: Double = 4
    /// cost 高于此值视为不匹配
    public var badCost: Double = 22
    /// 最佳/次优 cost 之比低于此值时唯一性满分，高于 `ambiguousRatio` 时为 0
    public var distinctRatio: Double = 0.3
    public var ambiguousRatio: Double = 0.7

    public init() {}

    public func detectOverlap(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, minimumOverlap: Int) throws -> OverlapResult {
        try evaluate(upper: upper, lower: lower, fixed: fixed, minimumOverlap: minimumOverlap).result
    }

    /// 检测过程的中间量，供 `detectOverlap` 和诊断测试使用。
    struct Evaluation {
        var result: OverlapResult
        var costs: [Double] = []
        var best: Int?
        var bestCost: Double = .infinity
        var secondCost: Double = .infinity
        var absolute: Double = 0
        var uniqueness: Double = 0
    }

    func evaluate(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, minimumOverlap: Int) throws -> Evaluation {
        guard upper.width == lower.width else { throw StitchError.mismatchedWidths }
        let upperScroll = upper.height - fixed.top - fixed.bottom
        let lowerScroll = lower.height - fixed.top - fixed.bottom
        guard upperScroll > 0, lowerScroll > 0 else { throw StitchError.invalidFixedRegions }
        let noOverlap = OverlapResult(offset: upperScroll, confidence: 0)

        let bins = min(binCount, upper.width)
        let a = Signatures(upper, rows: fixed.top..<(fixed.top + upperScroll), bins: bins, informativeDetail: informativeDetail)
        let b = Signatures(lower, rows: fixed.top..<(fixed.top + lowerScroll), bins: bins, informativeDetail: informativeDetail)

        let minOverlap = max(1, minimumOverlap)
        let minInformative = max(3, minOverlap / 4)
        let maxOffset = upperScroll - minOverlap
        guard maxOffset >= 0 else { return Evaluation(result: noOverlap) }

        var costs = [Double](repeating: .infinity, count: maxOffset + 1)
        var scratch = [Float](repeating: 0, count: min(upperScroll, lowerScroll) * bins)
        for offset in 0...maxOffset {
            let n = min(upperScroll - offset, lowerScroll)
            guard n >= minOverlap else { continue }
            let informative = a.informativeUnion(with: b, upperStart: offset, count: n, scratch: &scratch)
            guard informative >= Float(minInformative) else { continue }
            let difference = a.absoluteDifference(with: b, upperStart: offset, count: n, scratch: &scratch)
            costs[offset] = Double(difference) / Double(bins) / Double(informative)
        }

        var evaluation = Evaluation(result: noOverlap, costs: costs)
        guard let best = costs.indices.min(by: { costs[$0] < costs[$1] }), costs[best].isFinite else { return evaluation }
        let bestCost = costs[best]
        evaluation.best = best
        evaluation.bestCost = bestCost
        guard bestCost <= badCost else { return evaluation }

        // 最佳点所在的低谷：向两侧走到 cost 不再上升为止
        var left = best, right = best
        while left > 0, costs[left - 1].isFinite, costs[left - 1] >= costs[left] { left -= 1 }
        while right < maxOffset, costs[right + 1].isFinite, costs[right + 1] >= costs[right] { right += 1 }
        left = min(left, best - 2)
        right = max(right, best + 2)
        let secondCost = costs.indices.lazy.filter { $0 < left || $0 > right }.map { costs[$0] }.min() ?? .infinity

        let absolute = Self.ramp(bestCost, from: badCost, to: goodCost)
        let epsilon = 0.5
        let ratio = secondCost.isFinite ? (bestCost + epsilon) / (secondCost + epsilon) : 0
        let uniqueness = Self.ramp(ratio, from: ambiguousRatio, to: distinctRatio)
        evaluation.secondCost = secondCost
        evaluation.absolute = absolute
        evaluation.uniqueness = uniqueness
        evaluation.result = OverlapResult(offset: best, confidence: min(absolute, uniqueness))
        return evaluation
    }

    /// cost 曲线的局部极小值（只取 cost ≤ badCost 的），按 cost 升序，彼此至少相隔 3 行。
    public func candidateOffsets(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, minimumOverlap: Int, limit: Int) throws -> [Int] {
        let costs = try evaluate(upper: upper, lower: lower, fixed: fixed, minimumOverlap: minimumOverlap).costs
        var minima: [Int] = []
        for o in costs.indices where costs[o].isFinite && costs[o] <= badCost {
            let leftOK = o == 0 || costs[o] <= costs[o - 1]
            let rightOK = o == costs.count - 1 || costs[o] <= costs[o + 1]
            if leftOK && rightOK { minima.append(o) }
        }
        minima.sort { costs[$0] < costs[$1] || (costs[$0] == costs[$1] && $0 < $1) }
        var picked: [Int] = []
        for o in minima where picked.allSatisfy({ abs($0 - o) >= 3 }) {
            picked.append(o)
            if picked.count == limit { break }
        }
        return picked
    }

    /// 线性映射：value 在 `from` 处为 0、`to` 处为 1，两端截断。
    static func ramp(_ value: Double, from zero: Double, to one: Double) -> Double {
        min(max((value - zero) / (one - zero), 0), 1)
    }
}

/// 一段连续行的行签名（行优先，每行 `bins` 个 Float）和信息行标记（1/0）。
struct Signatures {
    let bins: Int
    let rowCount: Int
    var values: [Float]
    var informative: [Float]

    init(_ plane: LumaPlane, rows: Range<Int>, bins: Int, informativeDetail: Double) {
        self.bins = bins
        rowCount = rows.count
        values = [Float](repeating: 0, count: rows.count * bins)
        informative = [Float](repeating: 0, count: rows.count)
        let width = plane.width
        var row = [Float](repeating: 0, count: width)
        plane.pixels.withUnsafeBufferPointer { buffer in
            row.withUnsafeMutableBufferPointer { floats in
                let f = floats.baseAddress!
                for (index, y) in rows.enumerated() {
                    vDSP_vfltu8(buffer.baseAddress! + y * width, 1, f, 1, vDSP_Length(width))
                    if LumaPlane.detail(ofFloatRow: f, width: width) > informativeDetail { informative[index] = 1 }
                    for bin in 0..<bins {
                        let x0 = bin * width / bins, x1 = (bin + 1) * width / bins
                        var mean: Float = 0
                        vDSP_meanv(f + x0, 1, &mean, vDSP_Length(max(x1 - x0, 1)))
                        values[index * bins + bin] = mean
                    }
                }
            }
        }
    }

    /// 上一张从 `upperStart` 起、下一张从 0 起的 `count` 行中，至少一侧是信息行的行数。
    func informativeUnion(with lower: Signatures, upperStart: Int, count: Int, scratch: inout [Float]) -> Float {
        var total: Float = 0
        informative.withUnsafeBufferPointer { a in
            lower.informative.withUnsafeBufferPointer { b in
                scratch.withUnsafeMutableBufferPointer { s in
                    vDSP_vmax(a.baseAddress! + upperStart, 1, b.baseAddress!, 1, s.baseAddress!, 1, vDSP_Length(count))
                    vDSP_sve(s.baseAddress!, 1, &total, vDSP_Length(count))
                }
            }
        }
        return total
    }

    /// 签名差的绝对值总和。
    func absoluteDifference(with lower: Signatures, upperStart: Int, count: Int, scratch: inout [Float]) -> Float {
        var total: Float = 0
        let length = vDSP_Length(count * bins)
        values.withUnsafeBufferPointer { a in
            lower.values.withUnsafeBufferPointer { b in
                scratch.withUnsafeMutableBufferPointer { s in
                    vDSP_vsub(b.baseAddress!, 1, a.baseAddress! + upperStart * bins, 1, s.baseAddress!, 1, length)
                    vDSP_svemg(s.baseAddress!, 1, &total, length)
                }
            }
        }
        return total
    }
}

/// 精修：在原图分辨率下，于粗结果附近逐像素搜索（architecture.md §4.2 第 7 点）。
///
/// 只比较抽样的信息行（最多 96 行），每张 1179 宽的截图精修约 1M 次运算。
enum OffsetRefiner {
    struct Result {
        var offset: Int
        /// 抽样行的平均像素差（0...255）。真实截图在正确位置通常为 0。
        var cost: Double
    }

    static func refine(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, around center: Int, window: Int) -> Result? {
        let upperScroll = upper.height - fixed.top - fixed.bottom
        let lowerScroll = lower.height - fixed.top - fixed.bottom
        let low = max(0, center - window)
        let high = min(upperScroll - 1, center + window)
        guard low <= high else { return nil }
        let shortest = min(upperScroll - high, lowerScroll)
        guard shortest >= 1 else { return nil }

        // 在所有候选都覆盖的范围内抽样，优先信息行
        let candidates = stride(from: 0, to: shortest, by: max(1, shortest / 200)).map { $0 }
        var rows = candidates.filter { lower.rowDetail(fixed.top + $0) > 1.0 }
        if rows.count < 8 { rows = candidates }
        if rows.count > 96 { rows = stride(from: 0, to: rows.count, by: rows.count / 96 + 1).map { rows[$0] } }

        var best: Result?
        for offset in low...high {
            var sum = 0.0
            for r in rows {
                sum += upper.rowDifference(fixed.top + offset + r, lower, fixed.top + r)
            }
            let cost = sum / Double(rows.count)
            if let current = best {
                let closer = abs(offset - center) < abs(current.offset - center)
                if cost < current.cost || (cost == current.cost && closer) { best = Result(offset: offset, cost: cost) }
            } else {
                best = Result(offset: offset, cost: cost)
            }
        }
        return best
    }
}

/// 在原图上逐个验证候选（修复「周期内容 / 短重叠时选错候选导致丢行」）。
///
/// 缩小后的分析图分不清「第 5 条消息」和「第 10 条消息」，几个间隔一个周期的候选 cost 几乎相同。
/// 原图上逐像素比较能区分大多数情况；仍然区分不开（内容真的每隔一段完全重复、或真实重叠太短根本不在候选里）时，
/// 按「宁可重复、不丢内容」返回不重叠。
enum CandidateVerifier {
    struct Verified {
        var offset: Int
        /// 抽样信息行中与上一张完全一致（平均差 ≤ 1）的比例。只统计重叠区的「内部」（见 `verify`）
        var exactFraction: Double
        /// 同一批内部抽样行的平均像素差（0...255）
        var meanCost: Double
        var sampledRows: Int
        /// 逐像素比较几乎全对不上时（`exactFraction` 低于 `minimumExactFraction`），改用「形状一致」（`RowSimilarity`）
        /// 再看一遍：同一批抽样行里，有内容的行中形状一致的比例。只在这时计算，否则为 0
        var tolerantFraction: Double = 0
        /// 参与 `tolerantFraction` 的行数（两侧都是空白的行不计）
        var tolerantRows: Int = 0
    }

    /// 至少这么多个信息行才算验证过
    static let minimumRows = 8
    /// 次优候选的完全匹配比例与最佳相差不到这么多，就认为无法区分
    static let ambiguityMargin = 0.15
    /// 最佳候选的完全匹配比例低于此值，认为不可信
    static let minimumExactFraction = 0.5
    /// 「完美吻合」：内部抽样行全部逐像素一致。真实的对齐位置一定是完美的（动态内容除外）。
    /// 必须是「全部」：周期内容的错位候选常常有 95% 的行吻合（M1-V 短重叠实测 0.95），只差几行不同的文字
    static let perfectFraction = 0.995
    /// 周期内容靠「唯一完美候选」选出的拼缝的置信度：结果大概率正确，但仍要用户确认（标橙）
    static let periodicResolvedConfidence = 0.45
    /// 比较时忽略重叠区两端各占屏高这么多的行：下一张顶部的半透明导航栏、上一张底部的悬浮搜索栏和工具栏
    /// 会透出或遮住内容，正确的对齐在这里也对不上（M1-V 设置首页、Safari 实测）
    static let overlayBandFraction = 0.09
    /// 比较时忽略最右侧这么宽的列：滚动条在两张截图里位置不同
    static let scrollIndicatorFraction = 0.05

    static func verify(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, center: Int, window: Int) -> Verified? {
        guard let refined = OffsetRefiner.refine(upper: upper, lower: lower, fixed: fixed, around: center, window: window) else { return nil }
        let upperScroll = upper.height - fixed.top - fixed.bottom
        let lowerScroll = lower.height - fixed.top - fixed.bottom
        let n = min(upperScroll - refined.offset, lowerScroll)
        guard n > 0 else { return nil }
        let columns = 0..<(upper.width - Int(Double(upper.width) * scrollIndicatorFraction))
        // 重叠区足够长时只看内部；太短（短重叠）时仍看全部，不放宽判断
        let band = Int(Double(lower.height) * overlayBandFraction)
        let interior = n - 2 * band >= Int(Double(lower.height) * 0.1) ? band..<(n - band) : 0..<n
        var matched = 0, rows = 0
        var cost = 0.0
        for k in stride(from: interior.lowerBound, to: interior.upperBound, by: max(1, interior.count / 160))
        where lower.rowDetail(fixed.top + k) > 1.0 {
            rows += 1
            let difference = upper.rowDifference(fixed.top + refined.offset + k, lower, fixed.top + k, columns: columns)
            cost += difference
            if difference <= 1.0 { matched += 1 }
        }
        let fraction = rows >= minimumRows ? Double(matched) / Double(rows) : 0
        let meanCost = rows > 0 ? cost / Double(rows) : refined.cost
        var result = Verified(offset: refined.offset, exactFraction: fraction, meanCost: meanCost, sampledRows: rows)
        if fraction < minimumExactFraction {
            var same = 0, compared = 0
            for k in stride(from: interior.lowerBound, to: interior.upperBound, by: max(1, interior.count / 160))
            where lower.rowDetail(fixed.top + k) > 1.0 {
                switch RowSimilarity.compare(upper, fixed.top + refined.offset + k, lower, fixed.top + k, columns: columns) {
                case .same: same += 1; compared += 1
                case .different: compared += 1
                case .blank: break
                }
            }
            result.tolerantRows = compared
            result.tolerantFraction = compared >= minimumTolerantRows ? Double(same) / Double(compared) : 0
        }
        return result
    }

    /// 「形状一致」判断至少要有这么多有内容的行
    static let minimumTolerantRows = 16
    /// 「形状一致」的比例不低于这个值才算重叠（逐像素比较时是 0.5：这里的判断更宽松，要求相应更严）
    static let minimumTolerantFraction = 0.9
    /// 另一个明显不同的位置的「形状一致」比例要比最佳低这么多，否则无法区分
    static let tolerantAmbiguityMargin = 0.3

    /// 逐像素没有可信候选时的后备：屏幕固定的渐变背景透过半透明卡片，同一内容在不同位置亮度不同（固定背景样本实测）。
    /// 只认唯一且几乎全部形状一致的候选；否则仍是不重叠。
    static func decideTolerant(_ candidates: [Verified], upperScroll: Int, window: Int,
                               shapeRepeats: (Verified) -> Bool) -> OverlapResult? {
        let ranked = candidates.filter { $0.tolerantRows >= minimumTolerantRows }.sorted {
            $0.tolerantFraction != $1.tolerantFraction ? $0.tolerantFraction > $1.tolerantFraction : $0.meanCost < $1.meanCost
        }
        guard let best = ranked.first, best.tolerantFraction >= minimumTolerantFraction else { return nil }
        let rival = candidates.filter { abs($0.offset - best.offset) > window }.map(\.tolerantFraction).max() ?? 0
        let gap = best.tolerantFraction - rival
        guard gap >= tolerantAmbiguityMargin, !shapeRepeats(best) else { return nil }
        let quality = RowSignatureOverlapDetector.ramp(best.tolerantFraction, from: minimumTolerantFraction, to: 0.97)
        let uniqueness = RowSignatureOverlapDetector.ramp(gap, from: tolerantAmbiguityMargin, to: tolerantAmbiguityMargin + 0.15)
        let pixel = RowSignatureOverlapDetector.ramp(best.meanCost, from: 12, to: 2)
        return OverlapResult(offset: best.offset, confidence: min(quality, uniqueness, pixel))
    }

    /// 从已验证的候选中做决定。没有可信候选、或无法区分时返回「不重叠」。
    /// - Parameter shapeRepeats: 按形状选出的位移在别处是否也吻合（见 `shapeRepeats(upper:lower:fixed:offset:window:)`），
    ///   只在逐像素没有可信候选、改按形状判断时调用
    static func decide(_ candidates: [Verified], upperScroll: Int, window: Int,
                       shapeRepeats: (Verified) -> Bool = { _ in true }) -> OverlapResult {
        let noOverlap = OverlapResult(offset: upperScroll, confidence: 0)
        let ranked = candidates.sorted {
            $0.exactFraction != $1.exactFraction ? $0.exactFraction > $1.exactFraction : $0.meanCost < $1.meanCost
        }
        guard let best = ranked.first, best.exactFraction >= minimumExactFraction else {
            return decideTolerant(candidates, upperScroll: upperScroll, window: window, shapeRepeats: shapeRepeats) ?? noOverlap
        }
        // 另一个明显不同的位置形状同样吻合、只是亮度不同：屏幕固定的渐变下，周期内容错开一个周期、位移又小时，
        // 亮度变化小到逐像素也「吻合」，真实位置反而对不上。这时逐像素的结果不能单独作数，保留整屏
        if candidates.contains(where: { abs($0.offset - best.offset) > window && isTolerantMatch($0) }) {
            return noOverlap
        }
        let rival = ranked.dropFirst().first { abs($0.offset - best.offset) > window }
        let gap = best.exactFraction - (rival?.exactFraction ?? 0)
        let pixel = RowSignatureOverlapDetector.ramp(best.meanCost, from: 12, to: 2)
        // 两张截图的可滚动区域完全相同（没有滚动、滚到底回弹）：偏移 0 是确定的，即使列表内容有周期
        if best.offset <= window, isPerfect(best), !(rival.map(isPerfect) ?? false) {
            return OverlapResult(offset: best.offset, confidence: pixel)
        }
        // 另一个明显不同的位置几乎同样吻合：先尝试用周期规则区分，区分不了就保留整屏
        if gap < ambiguityMargin {
            return resolvePeriodic(candidates, window: window) ?? noOverlap
        }
        // 重叠区内部（已避开半透明栏和滚动条）的完全匹配比例 0.9 即满分
        let quality = RowSignatureOverlapDetector.ramp(best.exactFraction, from: minimumExactFraction, to: 0.9)
        let uniqueness = RowSignatureOverlapDetector.ramp(gap, from: ambiguityMargin, to: ambiguityMargin + 0.1)
        return OverlapResult(offset: best.offset, confidence: min(quality, uniqueness, pixel))
    }

    /// 形状比较时，别的位移离最佳至少这么远（屏高比例）才算「另一个位置」：图片相邻几行本来就很像
    static let tolerantRivalSeparation = 0.04

    /// 按形状选出的位移是否唯一。粗检测给出的候选可能漏掉别的吻合位置（周期内容、真实位置被悬浮栏搅乱），
    /// 这里不依赖候选，逐个试所有位移：同一批抽样行在别的位移下形状吻合的比例，与最佳相差不到
    /// `tolerantAmbiguityMargin`，就认为内容在重复，选不出。
    static func shapeRepeats(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, offset: Int, window: Int) -> Bool {
        let upperScroll = upper.height - fixed.top - fixed.bottom
        let lowerScroll = lower.height - fixed.top - fixed.bottom
        let n = min(upperScroll - offset, lowerScroll)
        guard n > 0 else { return true }
        let columns = 0..<(upper.width - Int(Double(upper.width) * scrollIndicatorFraction))
        let step = 3
        let band = Int(Double(lower.height) * overlayBandFraction)
        let interior = n - 2 * band >= Int(Double(lower.height) * 0.1) ? band..<(n - band) : 0..<n
        // 与 `verify` 相同的抽样密度，只留有内容的行，最多 64 行
        let informative: [(k: Int, row: RowSimilarity.Row)] = stride(from: interior.lowerBound, to: interior.upperBound,
                                                                      by: max(1, interior.count / 160)).compactMap { k in
            guard lower.rowDetail(fixed.top + k) > 1.0 else { return nil }
            let row = RowSimilarity.row(lower, fixed.top + k, columns: columns, step: step)
            return row.informative ? (k, row) : nil
        }
        let samples = stride(from: 0, to: informative.count, by: informative.count / 64 + 1).map { informative[$0] }
        var cache = [RowSimilarity.Row?](repeating: nil, count: upperScroll)
        func fraction(at shift: Int) -> Double? {
            var same = 0, compared = 0
            for sample in samples where sample.k + shift < upperScroll {
                let index = sample.k + shift
                let row = cache[index] ?? RowSimilarity.row(upper, fixed.top + index, columns: columns, step: step)
                cache[index] = row
                compared += 1
                if RowSimilarity.compare(row, sample.row) == .same { same += 1 }
            }
            return compared >= minimumTolerantRows ? Double(same) / Double(compared) : nil
        }
        guard let reference = fraction(at: offset) else { return true }
        let separation = max(window + 1, Int(Double(lower.height) * tolerantRivalSeparation))
        for shift in 0..<upperScroll where abs(shift - offset) >= separation {
            if let other = fraction(at: shift), other >= reference - tolerantAmbiguityMargin { return true }
        }
        return false
    }

    static func isTolerantMatch(_ c: Verified) -> Bool {
        c.tolerantRows >= minimumTolerantRows && c.tolerantFraction >= minimumTolerantFraction
    }

    static func isPerfect(_ c: Verified) -> Bool {
        c.sampledRows >= minimumRows && c.exactFraction >= perfectFraction && c.meanCost <= 0.5
    }

    /// 周期重复内容（列表里很多行长得一样）：几个相隔一个周期的候选都几乎吻合。
    ///
    /// 正确的对齐一定逐像素完美；只要某个候选在重叠区内有若干行对不上，它就不是答案。
    /// - 只有一个完美候选 → 选它；
    /// - 有多个完美候选（周期链）→ 选重叠最多（偏移最小）的那个，但前提是比它重叠更多的位置上，
    ///   有一个「几乎吻合但有几行对不上」的候选：说明周期在那里被打破（例如列表中某一行文字不同），
    ///   重叠最多的完美候选覆盖了这些不同的行仍然完全一致，才是真实位置。
    /// - 否则（内容完全周期）无法区分 → nil，由调用方保留整屏。
    /// 选出的拼缝一律标橙，交给用户确认。
    static func resolvePeriodic(_ candidates: [Verified], window: Int) -> OverlapResult? {
        let perfect = candidates.filter(isPerfect).sorted { $0.offset < $1.offset }
        guard let chosen = perfect.first else { return nil }
        let distinctPerfect = perfect.filter { abs($0.offset - chosen.offset) > window }
        if !distinctPerfect.isEmpty {
            let broken = candidates.contains {
                $0.offset < chosen.offset - window && !isPerfect($0)
                    && $0.sampledRows >= minimumRows && $0.exactFraction >= 0.6 && $0.meanCost <= 3
            }
            guard broken else { return nil }
        } else {
            // 唯一完美：其余几乎吻合的候选必须确实有行对不上
            let nearMisses = candidates.filter { abs($0.offset - chosen.offset) > window && $0.exactFraction >= chosen.exactFraction - 0.01 }
            guard nearMisses.isEmpty else { return nil }
        }
        return OverlapResult(offset: chosen.offset, confidence: periodicResolvedConfidence)
    }
}
