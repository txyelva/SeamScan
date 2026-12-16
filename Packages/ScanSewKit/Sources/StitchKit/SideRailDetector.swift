import Foundation

/// 识别竖向滚动截图两侧的固定面板，包括 Duo 控件区和分栏侧边栏。
/// 静止列、邻近区域的滚动和足够宽的固定控件须同时成立，以排除留白、滚动条和字母索引。
public struct SideRailDetector: Sendable {
    /// 同一像素前后亮度差超过这个值算「变了」（留余量给 JPEG 压缩噪点）
    public var pixelThreshold: Int = 12
    /// 一列里变了的行不超过这个比例算「固定」（允许时间跳变、电量、角标）
    public var staticFraction: Double = 0.10
    /// 侧栏宽度占屏宽的比例范围
    public var minimumFraction: Double = 0.06
    public var maximumFraction: Double = 0.4
    /// 边界附近的内容列（宽 `boundaryBandFraction` 屏宽）平均至少这么多行在变
    public var boundaryDynamicFraction: Double = 0.25
    public var boundaryBandFraction: Double = 0.01
    /// 一对图整体至少这么多像素在变，才算滚动过（没滚动的一对不提供信息）
    public var minimumPairChange: Double = 0.05
    /// 分布在整条侧栏的控件需要满足的信息行比例。端部集中控件使用此比例的四分之一。
    public var minimumInformativeFraction: Double = 0.04
    /// 侧栏一行的最大亮度差不低于这个值算有图标或文字
    public var informativeRange: Int = 24
    /// 「单份侧栏」分界：干净空隙至少这么高（屏高比例）
    public var minimumGapFraction: Double = 0.01

    public init() {}

    /// - Parameter planes: 同一台设备、按顺序的截图灰度图（原图分辨率，至少两张）
    public func detect(in planes: [LumaPlane]) -> FixedSideRails {
        guard planes.count >= 2, let first = planes.first, let last = planes.last,
              planes.allSatisfy({ $0.width == first.width && $0.height == first.height }) else { return .none }
        let width = first.width, height = first.height
        guard width >= 50, height >= 50 else { return .none }

        let comparisons = zip(planes, planes.dropFirst()).map { ColumnChange($0, $1, threshold: pixelThreshold) }
        let pairs = comparisons.filter { $0.overall >= minimumPairChange }
        guard !pairs.isEmpty else { return .none }
        var change = [Double](repeating: 0, count: width)
        for pair in pairs {
            for x in 0..<width { change[x] += pair.columns[x] / Double(pairs.count) }
        }

        let minimum = Int((Double(width) * minimumFraction).rounded(.up))
        let maximum = Int(Double(width) * maximumFraction)
        guard minimum > 0, maximum >= minimum else { return .none }
        let band = max(4, Int(Double(width) * boundaryBandFraction))
        let edgeLimit = max(2, Int(Double(width) * 0.015))
        // 任一对图里出现的滚动条都要检查。变化必须局限于屏幕边缘，内侧仍有连续的静止带。
        var edgeChange = [Double](repeating: 0, count: width)
        let outerWidth = edgeLimit * 2
        let outerColumns = Array(0..<outerWidth) + Array((width - outerWidth)..<width)
        for pair in comparisons {
            for x in outerColumns { edgeChange[x] = max(edgeChange[x], pair.columns[x]) }
        }

        func candidate(fromLeft: Bool) -> (width: Int, edgeInset: Int) {
            func x(_ offset: Int) -> Int { fromLeft ? offset : width - 1 - offset }
            let edgeOffsets = 0..<edgeLimit
            let lastChanged = edgeOffsets.last { edgeChange[x($0)] > staticFraction / 2 }
            var edgeInset = 0
            if let lastChanged, (edgeLimit..<(edgeLimit * 2)).allSatisfy({ edgeChange[x($0)] <= staticFraction / 2 }) {
                // 留出 JPEG 振铃的邻列。
                edgeInset = lastChanged + 1 + RailRows.half
            }

            var run = edgeInset
            while run < width, change[x(run)] <= staticFraction { run += 1 }
            guard (minimum...maximum).contains(run), run + 2 * band <= width else { return (0, 0) }

            func average(_ offsets: Range<Int>) -> Double {
                offsets.reduce(0) { $0 + change[x($1)] } / Double(offsets.count)
            }
            let adjacent = average(run..<(run + band))
            let farther = average((run + band)..<(run + 2 * band))
            // 圆角卡片的最外几列变化较少。允许往里看一带，同时要求近端已经开始变化。
            if adjacent >= boundaryDynamicFraction { return (run, edgeInset) }
            guard adjacent >= boundaryDynamicFraction * 0.65, farther >= boundaryDynamicFraction
            else { return (0, 0) }
            // 渐变边界上已出现滚动变化的抗锯齿列仍属于内容区。
            let stableEnd = max(edgeInset, run - band)
            while run > stableEnd, change[x(run - 1)] > staticFraction / 2 { run -= 1 }
            return run >= minimum ? (run, edgeInset) : (0, 0)
        }

        let left = candidate(fromLeft: true), right = candidate(fromLeft: false)
        guard left.width + right.width > 0, width - left.width - right.width >= width * 2 / 5 else { return .none }
        let content = left.width..<(width - right.width)

        func confirmed(_ columns: Range<Int>, width: Int, edgeInset: Int) -> SideRail? {
            guard width > 0, !columns.isEmpty else { return nil }
            let minimumRows = Double(height) * minimumInformativeFraction
            let minimumSpan = max(Int((Double(first.width) * 0.025).rounded(.up)), columns.count / 4)
            // 只在内容滚动时寻找固定控件。共同的横向顶/底栏、细字母索引和贯穿竖线不给侧栏投票。
            guard pairs.allSatisfy({
                let rows = $0.informativeStaticRows(rail: columns, content: content, range: informativeRange,
                                                    minimumSpan: minimumSpan)
                // 单颗悬浮按钮只覆盖少量行，且按钮旁的内容不一定每行都有变化。
                return Double(rows.total) >= minimumRows || Double(rows.atEnd) >= minimumRows / 4
            }) else { return nil }
            return split(rail: columns, first: first, last: last, width: width, edgeInset: edgeInset)
        }

        // 让开内容边界的卡片阴影，以及最外侧的滚动条。
        let leftEnd = max(left.edgeInset, left.width - max(2, left.width / 20))
        let rightEnd = width - right.edgeInset
        let rightStart = min(rightEnd, width - right.width + max(2, right.width / 20))
        return FixedSideRails(
            left: confirmed(left.edgeInset..<leftEnd, width: left.width, edgeInset: left.edgeInset),
            right: confirmed(rightStart..<rightEnd, width: right.width, edgeInset: right.edgeInset)
        )
    }

    /// 取首尾两张都干净的最长空隙。贴顶或贴底的长空白只需从有控件的一端取原图。
    func split(rail: Range<Int>, first: LumaPlane, last: LumaPlane, width: Int, edgeInset: Int) -> SideRail {
        let height = first.height
        let ignored = RailRows.structuralColumns(first, columns: rail)
        let a = RailRows(first, columns: rail, ignoring: ignored), b = RailRows(last, columns: rail, ignoring: ignored)
        let clean = (0..<height).map { a.isClean($0) && b.isClean($0) }
        var runs: [Range<Int>] = []
        var start: Int?
        for y in 0...height {
            if y < height, clean[y] {
                if start == nil { start = y }
            } else if let s = start {
                runs.append(s..<y)
                start = nil
            }
        }
        let minimumGap = max(8, Int(Double(height) * minimumGapFraction))
        let gaps = runs.filter { $0.count >= minimumGap }
        let interior = gaps.filter { $0.lowerBound > 0 && $0.upperBound < height }
        func longest(_ candidates: [Range<Int>]) -> Range<Int>? {
            candidates.max { $0.count < $1.count || ($0.count == $1.count && $0.lowerBound > $1.lowerBound) }
        }
        let middleGap = longest(interior)
        // 短的首尾留白常是侧栏内边距。只有足够长的贴边空白才用于判定单端控件。
        let edgeGap = longest(gaps.filter {
            ($0.lowerBound == 0 || $0.upperBound == height) && $0.count >= height / 4
        })
        if let edgeGap, edgeGap.count > (middleGap?.count ?? 0) {
            return SideRail(width: width, splitY: edgeGap.lowerBound == 0 ? 0 : height,
                            fillRow: edgeGap.lowerBound + edgeGap.count / 2, edgeInset: edgeInset)
        }
        if let gap = middleGap {
            let middle = gap.lowerBound + gap.count / 2
            return SideRail(width: width, splitY: middle, fillRow: middle, edgeInset: edgeInset)
        }
        // 没有空隙：整栏取末张，填充取末张起伏最小的行。
        let fill = clean.firstIndex(of: true) ?? (0..<height).min { b.peak[$0] < b.peak[$1] } ?? 0
        return SideRail(width: width, splitY: 0, fillRow: fill, edgeInset: edgeInset)
    }
}

/// 一对图在零位移下每列变化的行占比。
struct ColumnChange {
    /// `columns[x]`：第 x 列中前后差超过阈值的行占比
    var columns: [Double]
    /// 全图变化像素占比
    var overall: Double
    private let upper: LumaPlane
    private let lower: LumaPlane
    private let threshold: Int

    init(_ a: LumaPlane, _ b: LumaPlane, threshold: Int) {
        upper = a
        lower = b
        self.threshold = threshold
        let width = a.width, height = min(a.height, b.height)
        var counts = [Int](repeating: 0, count: width)
        var total = 0
        a.pixels.withUnsafeBufferPointer { pa in
            b.pixels.withUnsafeBufferPointer { pb in
                counts.withUnsafeMutableBufferPointer { c in
                    for y in 0..<height {
                        let row = y * width
                        for x in 0..<width where abs(Int(pa[row + x]) - Int(pb[row + x])) > threshold {
                            c[x] += 1
                            total += 1
                        }
                    }
                }
            }
        }
        columns = counts.map { Double($0) / Double(max(height, 1)) }
        overall = Double(total) / Double(max(width * height, 1))
    }

    /// 侧栏列固定（变化 ≤ 2%）、有图标文字，且同一行内容列在滚动（变化 ≥ 5%）的行数。
    func informativeStaticRows(
        rail: Range<Int>, content: Range<Int>, range: Int, minimumSpan: Int
    ) -> (total: Int, atEnd: Int) {
        let features = RailRows(upper, columns: rail, ignoring: RailRows.structuralColumns(upper, columns: rail))
        let width = upper.width, height = min(upper.height, lower.height)
        var rows = 0, top = 0, bottom = 0
        upper.pixels.withUnsafeBufferPointer { pa in
            lower.pixels.withUnsafeBufferPointer { pb in
                for y in 0..<height where features.featureSpan[y] >= minimumSpan {
                    let row = y * width
                    var contentChanged = 0
                    for x in content where abs(Int(pa[row + x]) - Int(pb[row + x])) > threshold { contentChanged += 1 }
                    guard Double(contentChanged) >= Double(content.count) * 0.05 else { continue }
                    var railChanged = 0, low = UInt8.max, high = UInt8.min
                    for x in rail {
                        let value = pa[row + x]
                        if abs(Int(value) - Int(pb[row + x])) > threshold { railChanged += 1 }
                        low = min(low, value)
                        high = max(high, value)
                    }
                    guard Double(railChanged) <= Double(rail.count) * 0.02, Int(high) - Int(low) >= range
                    else { continue }
                    rows += 1
                    if y < height / 4 { top += 1 }
                    if y >= height * 3 / 4 { bottom += 1 }
                }
            }
        }
        return (rows, max(top, bottom))
    }
}

/// 侧栏列每一行的「干净」程度：去掉横向平滑底色后的最大起伏、与上一行的差。
struct RailRows {
    /// 行内最大局部起伏（像素与左右 9 列平均值之差的最大值）：渐变底色约 0–3，图标、细线 ≥ 10
    var peak: [Int]
    /// 与上一行的最大差：图标的水平边缘这一行起伏小，但和上一行差得多
    var vertical: [Int]
    /// 非结构性起伏在横向覆盖的宽度。
    var featureSpan: [Int]

    static let peakLimit = 8
    static let verticalLimit = 8
    static let half = 4

    /// - Parameter ignoring: 不计入行内起伏的列（相对 `columns.lowerBound`）。贯穿整条侧栏的竖线
    ///   （分隔线、侧栏与内容底色的分界）每一行都一样，不妨碍逐行重复填充，所以不算图标
    init(_ plane: LumaPlane, columns: Range<Int>, ignoring: Set<Int> = []) {
        let count = columns.count
        let height = plane.height
        var peak = [Int](repeating: 0, count: height)
        var vertical = [Int](repeating: 0, count: height)
        var featureSpan = [Int](repeating: 0, count: height)
        let half = Self.half
        let counted = (0..<count).filter { !ignoring.contains($0) }
        plane.pixels.withUnsafeBufferPointer { p in
            var prefix = [Int](repeating: 0, count: count + 1)
            for y in 0..<height {
                let row = y * plane.width + columns.lowerBound
                for i in 0..<count { prefix[i + 1] = prefix[i] + Int(p[row + i]) }
                var worst = 0, step = 0, firstFeature: Int?
                for i in counted {
                    let a = max(0, i - half), b = min(count, i + half + 1)
                    let mean = (prefix[b] - prefix[a]) / (b - a)
                    let contrast = abs(Int(p[row + i]) - mean)
                    worst = max(worst, contrast)
                    if contrast > Self.peakLimit {
                        let first = firstFeature ?? i
                        firstFeature = first
                        featureSpan[y] = i - first + 1
                    }
                }
                if y > 0 {
                    for i in 0..<count { step = max(step, abs(Int(p[row + i]) - Int(p[row - plane.width + i]))) }
                }
                peak[y] = worst
                vertical[y] = step
            }
        }
        self.peak = peak
        self.vertical = vertical
        self.featureSpan = featureSpan
    }

    /// 贯穿侧栏的竖向边缘所在的列（及其平滑窗口内的邻列）：至少 80% 的行在这里左右亮度差 > 12。
    static func structuralColumns(_ plane: LumaPlane, columns: Range<Int>) -> Set<Int> {
        let count = columns.count
        guard count > 1 else { return [] }
        var edges = [Int](repeating: 0, count: count - 1)
        plane.pixels.withUnsafeBufferPointer { p in
            for y in 0..<plane.height {
                let row = y * plane.width + columns.lowerBound
                for i in 0..<(count - 1) where abs(Int(p[row + i]) - Int(p[row + i + 1])) > 12 { edges[i] += 1 }
            }
        }
        var ignored = Set<Int>()
        for i in edges.indices where edges[i] * 5 >= plane.height * 4 {
            for j in max(0, i - half)...min(count - 1, i + 1 + half) { ignored.insert(j) }
        }
        return ignored
    }

    func isClean(_ y: Int) -> Bool { peak[y] <= Self.peakLimit && vertical[y] <= Self.verticalLimit }
}

extension LumaPlane {
    /// 只保留 `columns` 范围内的列（Duo 侧栏：检测只在中间的内容列里做）。范围覆盖整行时原样返回。
    public func cropped(columns: Range<Int>) -> LumaPlane {
        let start = max(0, columns.lowerBound), end = min(width, columns.upperBound)
        guard start > 0 || end < width, end > start else { return self }
        let count = end - start
        var output = [UInt8](repeating: 0, count: count * height)
        pixels.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                for y in 0..<height {
                    (target.baseAddress! + y * count).update(from: source.baseAddress! + y * width + start, count: count)
                }
            }
        }
        return LumaPlane(width: count, height: height, pixels: output)
    }
}
