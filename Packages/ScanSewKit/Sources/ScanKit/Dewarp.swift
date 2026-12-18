import Accelerate
import CoreGraphics
import Foundation

/// 去弯曲（M6-4）：书页靠近中缝处翘起，拍出来的文字行是弯的。按竖条找出每一行文字的中心点，
/// 用整页样条模型拟合，再拉直文字行，并沿横向展开局部弧长（architecture.md §7.6）。
///
/// - 文字行少于 `minimumLines`、或者找不到足够长的行（纯图、封面、竖排）时原样返回
/// - 只用 Accelerate 和 Core Graphics，可以在 macOS 上测试
public struct Dewarp: Sendable {
    /// 分析时把图缩到宽度不超过这个值（整数倍缩小）
    public var analysisWidth = 1200
    /// 纵向切成多少条来找行
    public var stripCount = 36
    /// 至少要找到这么多行才处理
    public var minimumLines = 5
    /// 一行至少横跨页宽的这个比例才参与拟合（标题、短行不算）
    public var minimumLineSpan = 0.45
    /// 位移超过页高的这个比例时认为检测出错，不处理
    public var maximumShiftFraction = 0.16
    /// 检测点相对整页模型的均方根残差超过行距的这个比例时，认为不是一张连续弯曲的书页，不处理
    public var maximumFitErrorFraction = 0.055
    /// 行距超过页高的这个比例时不处理（正文行距一般 < 6%）
    public var maximumPitchFraction = 0.12

    /// 横向弧长补偿的强度。0 仅拉直文字行，1 使用完整的受限弧长估计。
    public var horizontalStrength = 0.75
    /// 单位源宽的最大额外展开量，归一化到原画布宽度之前。
    public var maximumHorizontalStretch = 0.24
    /// Refines short lines only after the original page model has passed its safety checks.
    public var refinesBookBaselines = false

    public init() {}

    /// 检测结果（调试和测试用）
    public struct Analysis: Sendable {
        /// 整页弯曲模型：第 i 行在列 x 处的 y = rows[i] + Σₖ (p[k] + q[k]·vᵢ)·Bₖ(x)，
        /// Bₖ 是 [x0, x1] 上均匀节点的三次 B 样条基，vᵢ = (levels[i] − yCenter) / yScale（levels = 该行检测点的平均高度）。坐标都是原图像素
        public var rows: [Double]
        public var levels: [Double]
        public var p: [Double]
        public var q: [Double]
        /// 样条定义域（检测到文字的横向范围）
        public var x0: Double, x1: Double
        public var yCenter: Double, yScale: Double
        /// 定义域外按端点斜率线性外推的最大距离；再往外保持不变（页边没有文字，不需要也不应该继续弯）
        public var extrapolation: Double = 0
        /// 拉直后每行所在的 y（原图像素）
        public var targets: [Double]
        /// 最大纵向位移（原图像素）
        public var maxShift: Double
        /// 检测点相对模型的均方根残差（原图像素）
        public var fitError: Double = 0
        /// 行距（原图像素，相邻行高度差的中位数）
        public var pitch: Double = 0

        /// 源图等距横向节点对应的输出位置。nil 时横轴恒等。
        var horizontal: [Double]? = nil
        var baselineAdjustments: [BookBaselineAdjustment]? = nil
        var textPageColumns: ClosedRange<Double>? = nil

        public var lineCount: Int { rows.count }

        func horizontalPositions(width: Double, reference: Double, strength: Double, limit: Double,
                                 advances: [(x: Double, pitch: Double)]) -> [Double]? {
            let strength = min(1, max(0, strength)), limit = min(0.5, max(0, limit))
            guard strength > 0, limit > 0 else { return nil }
            let intervals = 96
            let step = width / Double(intervals)
            let referenceSlope = slope(0, at: reference)
            let referenceAdvance = advances.map(\.pitch).sorted().dropFirst(max(0, advances.count - 2)).first
            func measuredStretch(at x: Double) -> Double {
                guard let referenceAdvance, let first = advances.first, let last = advances.last else { return 0 }
                let pitch: Double
                if x <= first.x { pitch = first.pitch }
                else if x >= last.x { pitch = last.pitch }
                else {
                    let i = advances.firstIndex { $0.x >= x }!
                    let a = advances[i - 1], b = advances[i]
                    let t = (x - a.x) / (b.x - a.x)
                    pitch = a.pitch + (b.pitch - a.pitch) * t * t * (3 - 2 * t)
                }
                return max(0, referenceAdvance / pitch - 1.015)
            }
            var positions = [0.0]
            for i in 0..<intervals {
                let x = (Double(i) + 0.5) * step
                let sample = max(x0, min(x1, x))
                let edge = max(0, 1 - abs(x - sample) / max(step, extrapolation * 2))
                // 图像弧长是柱面展开的保守代理。先扣除参考列的全局倾斜，再逐段累积。
                let gradient = slope(0, at: sample) - referenceSlope
                let arc = max(0, hypot(1, gradient) - 1 - 0.005)
                // Text pitch observes foreshortening even when the camera views the curl
                // almost head-on and the projected baselines have small slopes.
                let extra = min(limit, max(arc, measuredStretch(at: sample)))
                positions.append(positions[i] + step * (1 + strength * edge * extra))
            }
            let total = positions[intervals]
            guard total - width >= 0.5 else { return nil }
            return positions.map { $0 * width / total }
        }
        var segments: Int { p.count - 3 }

        /// 第 i 行在列 x 处的 y
        public func lineY(_ i: Int, at x: Double) -> Double {
            let v = (levels[i] - yCenter) / yScale
            let adjustment = baselineAdjustments?[i].offset(at: x) ?? 0
            if x < x0 {
                let d = min(x0 - x, extrapolation)
                return rows[i] + curve(v, at: x0) - d * slope(v, at: x0) + adjustment
            }
            if x > x1 {
                let d = min(x - x1, extrapolation)
                return rows[i] + curve(v, at: x1) + d * slope(v, at: x1) + adjustment
            }
            return rows[i] + curve(v, at: x) + adjustment
        }

        func curve(_ v: Double, at x: Double) -> Double { Self.evaluate(p, q, v, at: x, x0: x0, x1: x1) }
        func slope(_ v: Double, at x: Double) -> Double {
            let h = max(1, (x1 - x0) / Double(segments) * 0.25)
            let a = max(x0, x - h), b = min(x1, x + h)
            return (Self.evaluate(p, q, v, at: b, x0: x0, x1: x1) - Self.evaluate(p, q, v, at: a, x0: x0, x1: x1)) / max(1e-9, b - a)
        }
        /// 三次 B 样条基：返回起始控制点下标和 4 个权重
        @inline(__always)
        static func basis(_ x: Double, x0: Double, x1: Double, segments: Int) -> (Int, Double, Double, Double, Double) {
            let u = max(0, min(Double(segments), (x - x0) / max(1e-9, x1 - x0) * Double(segments)))
            let k = min(segments - 1, Int(u)), t = u - Double(k)
            let t2 = t * t, t3 = t2 * t, s = 1 - t
            return (k, s * s * s / 6, (3 * t3 - 6 * t2 + 4) / 6, (-3 * t3 + 3 * t2 + 3 * t + 1) / 6, t3 / 6)
        }

        static func evaluate(_ p: [Double], _ q: [Double], _ v: Double, at x: Double, x0: Double, x1: Double) -> Double {
            let (k, w0, w1, w2, w3) = basis(x, x0: x0, x1: x1, segments: p.count - 3)
            return w0 * (p[k] + q[k] * v) + w1 * (p[k + 1] + q[k + 1] * v)
                + w2 * (p[k + 2] + q[k + 2] * v) + w3 * (p[k + 3] + q[k + 3] * v)
        }
    }

    /// 压平。找不到足够的文字行、或者本来就平（位移 < `minimumShift`）时返回原图（同一个对象）。
    public func apply(_ image: CGImage) throws -> CGImage {
        guard let analysis = analyze(image) else { return image }
        return try remap(image, analysis)
    }

    /// 弯曲模型沿 x 的样条段数（段越多越能跟上书脊附近的急弯；平滑由二阶差分惩罚保证）
    public var splineSegments = 24
    /// 每段样条至少横跨这么多条纵条（检测点间距）：文字块窄时段数相应减少，否则样条会在点间摆动
    public var stripsPerSegment = 1.5
    /// 样条二阶差分惩罚的权重（相对每个检测点）
    public var smoothness = 0.05
    /// 最大位移不到这个值（像素）时视为本来就平，不处理（平直页检测噪声约 1.7 px）
    public var minimumShift = 3.0
    /// 页边留白不够、压平要把首行之上（末行之下）的一段压扁时，压缩超过这个比例且那一段里有墨迹
    /// （页码、页眉、贴边那一行的笔画）就整页不处理：拿不准就不处理，输出尺寸也不变
    public var maximumEdgeSqueeze = 0.10
    /// 上面那一段里墨迹像素（分析图上）达到这个数才算有内容，避开零星噪点
    public var edgeInkPixels = 12

    /// 找文字行并拟合整页弯曲模型。返回 nil 表示不处理。
    public func analyze(_ image: CGImage) -> Analysis? {
        guard let plane = Self.lumaPlane(image, maxWidth: analysisWidth) else { return nil }
        let ink = Self.inkMask(plane)
        let tracks = findLines(ink, width: plane.width, height: plane.height)
        let primary = fitPage(image, plane: plane, ink: ink, tracks: tracks, adaptive: false)
        // A precise fit to only a handful of widely spaced rows can miss the gutter
        // on the other lines. Try narrower strips when the evidence is sparse.
        if let primary, Double(primary.lineCount) * primary.pitch >= Double(image.height) * 0.62 {
            return refinedBookModel(primary, image: image, plane: plane, ink: ink)
        }

        var recovery = self
        recovery.stripCount = max(stripCount, 52)
        recovery.minimumLineSpan = min(minimumLineSpan, 0.28)
        let shorter = recovery.findLines(ink, width: plane.width, height: plane.height, adaptive: true)
        let secondary = recovery.fitPage(image, plane: plane, ink: ink, tracks: shorter, adaptive: true)
        let faintInk = Self.inkMask(plane, contrast: 0.82)
        let faint = recovery.findLines(faintInk, width: plane.width, height: plane.height, adaptive: true, subtractBackground: true)
        let tertiary = recovery.fitPage(image, plane: plane, ink: faintInk, tracks: faint, adaptive: true)
        let best = [primary, secondary, tertiary].compactMap { $0 }.max { a, b in
            a.lineCount < b.lineCount
        }
        guard best != nil || max(tracks.count, shorter.count, faint.count) >= 8 else { return nil }
        return refinedBookModel(best, image: image, plane: plane, ink: ink)
    }

    func fitPage(_ image: CGImage, plane: Plane, ink: [Bool], tracks: [[Point]], adaptive: Bool) -> Analysis? {
        guard tracks.count >= minimumLines else { return nil }
        let scale = Double(image.width) / Double(plane.width)
        let w0 = Double(image.width)
        // 按行的平均高度从上到下排序（找行时是从中间的纵条往外找的，顺序不保证）
        let scaled: [[(x: Double, y: Double)]] = tracks.map { track in
            track.map { (x: (Double($0.x) + 0.5) * scale, y: ($0.y + 0.5) * scale) }
        }
        func meanY(_ line: [(x: Double, y: Double)]) -> Double {
            line.reduce(0.0) { $0 + $1.y } / Double(line.count)
        }
        let lines = scaled.sorted { meanY($0) < meanY($1) }
        let allX = lines.flatMap { line in line.map { $0.x } }
        let span = (allX.min() ?? 0, allX.max() ?? w0)
        let stripPixels = w0 / Double(max(6, stripCount))
        let segments = max(4, min(splineSegments, Int((span.1 - span.0) / (stripPixels * stripsPerSegment))))
        guard span.1 - span.0 > w0 * 0.2,
              var model = Self.fitSurface(lines, segments: segments, smoothness: smoothness, xSpan: span, height: Double(image.height))
        else { return nil }
        // 去掉偏离模型太远的点（误连到相邻行、标点）再拟合一次
        var kept: [[(x: Double, y: Double)]] = []
        let initialHeights = (0..<model.lineCount).map { model.lineY($0, at: (span.0 + span.1) / 2) }.sorted()
        let initialGaps = zip(initialHeights.dropFirst(), initialHeights).map { $0 - $1 }.sorted()
        let initialPitch = initialGaps[initialGaps.count / 2]
        for (i, line) in lines.enumerated() {
            let residuals = line.map { abs($0.y - model.lineY(i, at: $0.x)) }
            let median = residuals.sorted()[residuals.count / 2]
            let cutoff = adaptive ? min(initialPitch * 0.26, max(scale * 2, median * 2.8)) : max(2.0, median * 3)
            let good = zip(line, residuals).filter { $0.1 <= cutoff }.map(\.0)
            if good.count >= 5 && (!adaptive || good.count * 3 >= line.count * 2) { kept.append(good) }
        }
        guard kept.count >= minimumLines,
              let refit = Self.fitSurface(kept, segments: segments, smoothness: smoothness, xSpan: span, height: Double(image.height))
        else { return nil }
        model = refit
        if adaptive {
            // Re-order at a common column. Averaging a short line over a different x range can swap
            // adjacent paragraph fragments on a steep page.
            let center = (span.0 + span.1) * 0.5
            let order = kept.indices.sorted { model.lineY($0, at: center) < model.lineY($1, at: center) }
            model.rows = order.map { refit.rows[$0] }
            model.levels = order.map { refit.levels[$0] }
            kept = order.map { kept[$0] }
        }
        var squared = 0.0, points = 0.0
        for (i, line) in kept.enumerated() {
            for p in line {
                let r: Double = p.y - model.lineY(i, at: p.x)
                squared += r * r
                points += 1
            }
        }
        model.fitError = (squared / max(1, points)).squareRoot()
        // 最外侧检测点是纵条的中心，文字还会再往外伸半条到一条宽
        model.extrapolation = stripPixels * (adaptive ? 1.5 : 1)

        // 参考列：弯曲最小（各行斜率绝对值之和最小）的那一列。书页远离中缝的一侧是平的，那里不动
        // 只在检测到文字的范围里找：范围外曲线被截平，斜率恒为 0，会被误选
        let w = Double(image.width)
        let samples = (0...40).map { w * Double($0) / 40 }
        let modelWidth = model.x1 - model.x0
        let inside: [Double] = (0...40).map { model.x0 + modelWidth * Double($0) / 40 }
        var reference = model.x0, bestSlope = Double.infinity
        for x in inside {
            // 用较宽的差分（±5% 页宽）比较斜率，避免选到样条的局部小摆动
            let h = w * 0.05
            let a = max(model.x0, x - h), b = min(model.x1, x + h)
            let totalChange = (0..<model.lineCount).reduce(0.0) { sum, i in
                let delta = model.lineY(i, at: b) - model.lineY(i, at: a)
                return sum + abs(delta)
            }
            let slope = totalChange / max(1, b - a)
            if slope < bestSlope { bestSlope = slope; reference = x }
        }
        model.targets = (0..<model.lineCount).map { model.lineY($0, at: reference) }
        // A B-spline is a convex combination of its controls. Checking their pairwise
        // spacing (plus both extrapolation endpoints) guards every column between samples.
        for i in 1..<model.lineCount {
            let gap = model.targets[i] - model.targets[i - 1]
            guard gap > 0 else { return nil }
            let base = model.rows[i] - model.rows[i - 1]
            let level = (model.levels[i] - model.levels[i - 1]) / model.yScale
            guard model.q.allSatisfy({ base + $0 * level >= gap * 0.3 }),
                  model.lineY(i, at: 0) - model.lineY(i - 1, at: 0) >= gap * 0.3,
                  model.lineY(i, at: w) - model.lineY(i - 1, at: w) >= gap * 0.3 else { return nil }
        }
        let gaps = zip(model.targets.dropFirst(), model.targets).map { $0 - $1 }.sorted()
        model.pitch = gaps[gaps.count / 2]
        // 检测到的行和一张平滑弯曲的纸对不上（混进了界面按钮行、表格线、两栏错位）：宁可不压平
        let fitLimit = adaptive ? max(maximumFitErrorFraction, 0.075) : maximumFitErrorFraction
        guard model.fitError <= model.pitch * fitLimit else { return nil }
        if adaptive {
            let supported = (0..<12).filter { band in
                let a = span.0 + (span.1 - span.0) * Double(band) / 12
                let b = span.0 + (span.1 - span.0) * Double(band + 1) / 12
                return kept.filter { line in line.contains { $0.x >= a && $0.x <= b } }.count >= 3
            }
            guard span.1 - span.0 >= w * 0.35, supported.count >= 10,
                  kept.count * 3 >= tracks.count * 2 else { return nil }
            let a = model.lineY(model.lineCount / 2, at: span.0)
            let b = model.lineY(model.lineCount / 2, at: span.1)
            let curvature = (1..<12).map { i in
                let t = Double(i) / 12
                let x = span.0 + (span.1 - span.0) * t
                let interpolated = a + (b - a) * t
                return abs(model.lineY(model.lineCount / 2, at: x) - interpolated)
            }.max() ?? 0
            guard curvature >= max(scale * 2, model.pitch * 0.08) else { return nil }
        }
        // 行距太大说明找到的不是正文行（界面按钮、零散标题）
        guard model.pitch <= Double(image.height) * maximumPitchFraction else { return nil }
        model.maxShift = (0..<model.lineCount).flatMap { i in samples.map { abs(model.lineY(i, at: $0) - model.targets[i]) } }.max() ?? 0
        guard model.maxShift <= Double(image.height) * maximumShiftFraction, model.maxShift >= minimumShift else { return nil }
        let h = Double(image.height)
        guard model.targets[0] > 0.5, model.targets[model.lineCount - 1] < h - 0.5 else { return nil }
        if squeezesEdgeContent(model, ink: ink, plane: plane, scale: scale, height: h) {
            // If the least-curved reference column puts pressure on a folio, move the
            // flattened text block as a unit within the available page margins.
            let targets = model.targets
            var foundRoom = false
            for fraction in [0.15, -0.15, 0.3, -0.3, 0.45, -0.45] {
                model.targets = targets.map { $0 + fraction * model.pitch }
                if model.targets[0] > 0.5, model.targets[model.lineCount - 1] < h - 0.5,
                   !squeezesEdgeContent(model, ink: ink, plane: plane, scale: scale, height: h) {
                    model.maxShift += abs(fraction * model.pitch)
                    foundRoom = model.maxShift <= h * maximumShiftFraction
                    break
                }
            }
            guard foundRoom else { return nil }
        }
        // A sparse or almost straight page can still benefit from a small vertical
        // correction, but its glyph pitch is too weak a cue for changing column widths.
        let weak = model.lineCount < 10 || model.maxShift < max(5 * scale, h * 0.009)
        if weak {
            guard !adaptive, model.fitError <= model.pitch * 0.04 else { return nil }
        } else if horizontalStrength > 0, maximumHorizontalStretch > 0 {
            let advances = Self.localAdvances(ink: ink, plane: plane, model: model, scale: scale)
            model.horizontal = model.horizontalPositions(width: w, reference: reference, strength: horizontalStrength,
                                                         limit: maximumHorizontalStretch, advances: advances)
        }
        return model
    }

    /// Estimate character advance in overlapping bands by pooling the horizontal
    /// autocorrelation of many short, deskewed text runs. This works without recognizing glyphs.
    static func localAdvances(ink: [Bool], plane: Plane, model: Analysis, scale: Double) -> [(x: Double, pitch: Double)] {
        let textWidth = (model.x1 - model.x0) / scale
        let span = Int(textWidth * 0.26)
        let rowPitch = model.pitch / scale
        let minLag = max(4, Int(rowPitch * 0.28))
        let maxLag = min(span / 6, Int(rowPitch * 0.95), 48)
        guard maxLag > minLag + 2 else { return [] }
        let thickness = max(2, Int(rowPitch * 0.23))
        var bands: [(x: Double, pitch: Double)] = []
        for window in 0..<7 {
            let start = max(0, Int(model.x0 / scale + Double(window) / 6 * (textWidth - Double(span))))
            let end = min(plane.width, start + span)
            guard end - start == span else { continue }
            var scores = [Double](repeating: 0, count: maxLag + 2)
            var rows = 0
            for line in 0..<model.lineCount {
                var profile = [Double](repeating: 0, count: span)
                for x in start..<end {
                    let center = Int(model.lineY(line, at: (Double(x) + 0.5) * scale) / scale)
                    var count = 0
                    for t in -thickness...thickness {
                        let y = center + t
                        if y >= 0, y < plane.height, ink[y * plane.width + x] { count += 1 }
                    }
                    profile[x - start] = Double(count)
                }
                let filled = profile.filter { $0 > 0 }.count
                guard filled > span / 3, filled < span * 19 / 20 else { continue }
                let mean = profile.reduce(0, +) / Double(span)
                let centered = profile.map { $0 - mean }
                let energy = centered.reduce(0) { $0 + $1 * $1 }
                guard energy > 0 else { continue }
                for lag in (minLag - 1)...(maxLag + 1) {
                    var dot = 0.0
                    for x in 0..<(span - lag) { dot += centered[x] * centered[x + lag] }
                    scores[lag] += dot / energy
                }
                rows += 1
            }
            guard rows >= 6 else { continue }
            let peaks = (minLag...maxLag).filter { lag in
                scores[lag] > scores[lag - 1] && scores[lag] >= scores[lag + 1]
            }
            guard let best = peaks.max(by: { scores[$0] < scores[$1] }), scores[best] >= Double(rows) * 0.20,
                  let lag = peaks.first(where: { scores[$0] >= scores[best] * 0.83 }) else { continue }
            let a = scores[lag - 1], b = scores[lag], c = scores[lag + 1]
            let peak = Double(lag) + (a - c) / (2 * (a - 2 * b + c))
            bands.append((Double(start + span / 2) * scale, peak))
        }
        // Require contiguous observations with a consistent fundamental period. A
        // window that locks onto a punctuation gap or a harmonic cannot steer the warp.
        guard bands.count >= 4 else { return [] }
        let median = bands.map(\.pitch).sorted()[bands.count / 2]
        let valid = bands.filter { abs($0.pitch / median - 1) <= 0.20 }
        return valid.count >= 4 ? valid : []
    }

    /// 页边很窄时（见 `columnDisplacement`），渐变段会把图边到首行（末行到图边）之间的原图压进更短的输出。
    /// 逐列检查：压缩比例超过 `maximumEdgeSqueeze`、并且被压的那段原图里有墨迹时返回 true。
    func squeezesEdgeContent(_ model: Analysis, ink: [Bool], plane: Plane, scale: Double, height: Double) -> Bool {
        let last = model.lineCount - 1, hold = model.pitch * 0.5
        var inkCount = 0
        for px in 0..<plane.width {
            let x = (Double(px) + 0.5) * scale
            // 首行之上：首行要往上拉（原图在下面）时才会压缩
            let topSource = model.lineY(0, at: x), topShift = topSource - model.targets[0]
            if topShift > 0 {
                let length = max(model.pitch, 2 * topShift)
                let fade = Self.edgeFade(room: model.targets[0] - 0.5, hold: hold, length: length, losesEdge: true)
                if fade.length < length || fade.hold < hold, topShift / (fade.length + topShift) > maximumEdgeSqueeze {
                    let end = min(plane.height, Int(((topSource - fade.hold) / scale).rounded(.up)))
                    for py in 0..<max(0, end) where ink[py * plane.width + px] { inkCount += 1 }
                }
            }
            // 末行之下：末行要往下拉（原图在上面）时才会压缩
            let bottomSource = model.lineY(last, at: x), bottomShift = bottomSource - model.targets[last]
            if bottomShift < 0 {
                let length = max(model.pitch, 2 * -bottomShift)
                let fade = Self.edgeFade(room: height - 0.5 - model.targets[last], hold: hold, length: length, losesEdge: true)
                if fade.length < length || fade.hold < hold, -bottomShift / (fade.length - bottomShift) > maximumEdgeSqueeze {
                    let start = max(0, Int(((bottomSource + fade.hold) / scale).rounded(.down)))
                    for py in min(start, plane.height)..<plane.height where ink[py * plane.width + px] { inkCount += 1 }
                }
            }
            if inkCount >= edgeInkPixels { return true }
        }
        return false
    }

    /// 整页联合最小二乘：每行一个高度 rows[i]，所有行共用样条系数 p[k]、q[k]（随行的高度线性变化）；
    /// 系数的二阶差分加惩罚，保证曲线平滑、检测点稀疏处不乱摆
    static func fitSurface(_ lines: [[(x: Double, y: Double)]], segments: Int, smoothness: Double,
                           xSpan: (Double, Double), height: Double) -> Analysis? {
        let n = lines.count
        guard n >= 3, segments >= 1 else { return nil }
        let controls = segments + 3
        let means = lines.map { line in line.reduce(0) { $0 + $1.y } / Double(line.count) }
        let yCenter = height / 2, yScale = height / 2
        let unknowns = n + 2 * controls
        var ata = [Double](repeating: 0, count: unknowns * unknowns)
        var atb = [Double](repeating: 0, count: unknowns)
        var points = 0
        for (i, line) in lines.enumerated() {
            let v = (means[i] - yCenter) / yScale
            for point in line {
                let (k, w0, w1, w2, w3) = Analysis.basis(point.x, x0: xSpan.0, x1: xSpan.1, segments: segments)
                // 非零项：rows[i]，p[k...k+3]，q[k...k+3]
                let index = [i, n + k, n + k + 1, n + k + 2, n + k + 3,
                             n + controls + k, n + controls + k + 1, n + controls + k + 2, n + controls + k + 3]
                let value = [1, w0, w1, w2, w3, w0 * v, w1 * v, w2 * v, w3 * v]
                for a in 0..<9 {
                    atb[index[a]] += value[a] * point.y
                    for b in 0..<9 { ata[index[a] * unknowns + index[b]] += value[a] * value[b] }
                }
                points += 1
            }
        }
        // 二阶差分惩罚（p 和 q 各自）
        let lambda = smoothness * Double(points) / Double(controls)
        for base in [n, n + controls] {
            for k in 0..<(controls - 2) {
                let index = [base + k, base + k + 1, base + k + 2], value = [1.0, -2.0, 1.0]
                for a in 0..<3 { for b in 0..<3 { ata[index[a] * unknowns + index[b]] += lambda * value[a] * value[b] } }
            }
        }
        // 极轻的正则：样条基之和为 1，整体平移和 rows 不可区分，取范数最小的解
        for k in n..<unknowns { ata[k * unknowns + k] += 1e-6 }
        guard let solution = solve(ata, atb, size: unknowns) else { return nil }
        return Analysis(rows: Array(solution[0..<n]), levels: means, p: Array(solution[n..<(n + controls)]),
                        q: Array(solution[(n + controls)...]), x0: xSpan.0, x1: xSpan.1,
                        yCenter: yCenter, yScale: yScale, targets: [], maxShift: 0)
    }

    /// 高斯消元（列主元）
    static func solve(_ a: [Double], _ b: [Double], size n: Int) -> [Double]? {
        var m = a, v = b
        for col in 0..<n {
            var pivot = col
            for r in (col + 1)..<max(col + 1, n) where abs(m[r * n + col]) > abs(m[pivot * n + col]) { pivot = r }
            guard abs(m[pivot * n + col]) > 1e-12 else { return nil }
            if pivot != col {
                for c in 0..<n { m.swapAt(col * n + c, pivot * n + c) }
                v.swapAt(col, pivot)
            }
            for r in 0..<n where r != col {
                let f = m[r * n + col] / m[col * n + col]
                if f == 0 { continue }
                for c in col..<n { m[r * n + c] -= f * m[col * n + c] }
                v[r] -= f * v[col]
            }
        }
        return (0..<n).map { v[$0] / m[$0 * n + $0] }
    }

    // MARK: - 找行

    struct Plane {
        var width: Int
        var height: Int
        var values: [UInt8]
    }

    static func lumaPlane(_ image: CGImage, maxWidth: Int) -> Plane? {
        let width = image.width, height = image.height
        guard width >= 64, height >= 64,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = ctx.data
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let factor = max(1, Int((Double(width) / Double(maxWidth)).rounded(.up)))
        let sw = width / factor, sh = height / factor
        var sums = [Float](repeating: 0, count: sw * sh)
        for y in 0..<(sh * factor) {
            let row = pixels + y * width * 4
            let base = (y / factor) * sw
            for x in 0..<(sw * factor) {
                let p = row + x * 4
                sums[base + x / factor] += 0.299 * Float(p[0]) + 0.587 * Float(p[1]) + 0.114 * Float(p[2])
            }
        }
        let n = Float(factor * factor)
        return Plane(width: sw, height: sh, values: sums.map { UInt8(min(255, $0 / n)) })
    }

    /// 墨迹：比附近的纸（大半径最大值滤波）暗 30% 以上。对阴影、渐变光不敏感
    static func inkMask(_ plane: Plane, contrast: Float = 0.7) -> [Bool] {
        let w = plane.width, h = plane.height
        let radius = max(3, w / 60)
        let kernel = vImagePixelCount(radius * 2 + 1)
        var source = plane.values
        var paper = [UInt8](repeating: 0, count: w * h)
        source.withUnsafeMutableBytes { s in
            paper.withUnsafeMutableBytes { p in
                var src = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                var dst = vImage_Buffer(data: p.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                vImageMax_Planar8(&src, &dst, nil, 0, 0, kernel, kernel, vImage_Flags(kvImageEdgeExtend))
            }
        }
        return (0..<(w * h)).map { i in paper[i] > 60 && Float(plane.values[i]) < Float(paper[i]) * contrast }
    }

    struct Point { var x: Int; var y: Double }

    /// 按纵条找每条的文字行中心，再把相邻纵条的中心连成行
    func findLines(_ ink: [Bool], width w: Int, height h: Int, adaptive: Bool = false, subtractBackground: Bool = false) -> [[Point]] {
        let strips = max(6, stripCount)
        let stripWidth = w / strips
        guard stripWidth >= 4 else { return [] }
        // 每条的行投影
        var peaksPerStrip: [[Double]] = []
        var allGaps: [Double] = []
        let smoothRadius = adaptive ? max(1, w / 310) : max(2, w / 150)
        for s in 0..<strips {
            let x0 = s * stripWidth, x1 = x0 + stripWidth
            var profile = [Float](repeating: 0, count: h)
            for y in 0..<h {
                var n = 0
                let row = y * w
                for x in x0..<x1 where ink[row + x] { n += 1 }
                profile[y] = Float(n)
            }
            var smooth = Self.boxMean(profile, radius: smoothRadius)
            if subtractBackground {
                let background = Self.boxMean(profile, radius: max(4, h / 60))
                smooth = zip(smooth, background).map { max(0, $0 - $1) }
            }
            // A finger or gutter shadow can dominate the absolute maximum in one strip.
            let top = adaptive ? smooth.sorted()[h * 9 / 10] : smooth.max() ?? 0
            let threshold = adaptive ? max(0.8, top * 0.45) : top * 0.25
            var peaks: [Double] = []
            guard top > 0 else { peaksPerStrip.append([]); continue }
            var y = 1
            while y < h - 1 {
                // 一段连续高于 25% 峰值的行 = 一个文字行，取墨迹加权中心
                if smooth[y] > threshold {
                    var sum: Float = 0, weighted: Float = 0
                    let start = y
                    while y < h, smooth[y] > threshold { sum += smooth[y]; weighted += smooth[y] * Float(y); y += 1 }
                    if y - start >= 2, !adaptive || y - start <= max(12, h / 28) {
                        peaks.append(Double(weighted / sum))
                    }
                } else {
                    y += 1
                }
            }
            for i in peaks.indices.dropFirst() {
                let gap = peaks[i] - peaks[i - 1]
                if !adaptive || (gap >= Double(h) / 90 && gap <= Double(h) / 11) { allGaps.append(gap) }
            }
            peaksPerStrip.append(peaks)
        }
        guard !allGaps.isEmpty else { return [] }
        let pitch = allGaps.sorted()[allGaps.count / 2]
        let tolerance = pitch * (adaptive ? 0.46 : 0.35)

        // 从中间的纵条往两边连
        var tracks: [[Point]] = []
        var used = peaksPerStrip.map { [Bool](repeating: false, count: $0.count) }
        let order = (0..<strips).sorted { a, b in
            abs(a - strips / 2) < abs(b - strips / 2)
        }
        for seedStrip in order {
            for (k, seedY) in peaksPerStrip[seedStrip].enumerated() where !used[seedStrip][k] {
                var claimed = [(seedStrip, k)]
                var track = [Point(x: seedStrip * stripWidth + stripWidth / 2, y: seedY)]
                for direction in [-1, 1] {
                    var current = seedY, slope = 0.0, s = seedStrip, misses = 0
                    var history: [(Int, Double)] = [(seedStrip, seedY)]
                    while misses < 2 {
                        s += direction
                        guard s >= 0, s < strips else { break }
                        let predicted = current + slope * Double(direction) * Double(misses + 1)
                        var best: (Int, Double)?
                        for (j, y) in peaksPerStrip[s].enumerated() where !used[s][j] && abs(y - predicted) <= tolerance {
                            if best == nil || abs(y - predicted) < abs(best!.1 - predicted) { best = (j, y) }
                        }
                        if let (j, y) = best {
                            claimed.append((s, j))
                            history.append((s, y))
                            if history.count >= 2 {
                                let (sa, ya) = history[history.count - 2]
                                slope = (y - ya) / Double(abs(s - sa))
                            }
                            current = y
                            misses = 0
                            track.append(Point(x: s * stripWidth + stripWidth / 2, y: y))
                        } else {
                            misses += 1
                        }
                    }
                }
                track.sort { $0.x < $1.x }
                let span = Double((track.last?.x ?? 0) - (track.first?.x ?? 0)) / Double(w)
                if track.count >= 6, span >= minimumLineSpan {
                    tracks.append(track)
                    for (s, j) in claimed { used[s][j] = true }
                } else if !adaptive {
                    for (s, j) in claimed { used[s][j] = true }
                }
            }
        }
        return tracks
    }

    // MARK: - 重采样

    /// 纵向位移场：输出 (x, y) 取原图 (x, y + d)。d 在每一列上按行插值：
    /// 第 i 行拉直后在 targets[i]，原来在 f_i(x)，所以 d = f_i(x) − targets[i]；行与行之间线性插值，首行之上、末行之下保持不变
    func remap(_ image: CGImage, _ analysis: Analysis) throws -> CGImage {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let source = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let output = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let src = source.data, let dst = output.data
        else { throw ScanError.processingFailed }
        source.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let inPixels = src.bindMemory(to: UInt32.self, capacity: width * height)
        let outPixels = dst.bindMemory(to: UInt32.self, capacity: width * height)

        let targets = analysis.targets
        let count = targets.count
        let horizontal = analysis.horizontal
        let sourcePixels = UnsafeSendable(inPixels)
        let outputPixels = UnsafeSendable(outPixels)
        let tileWidth = 32
        try Task.checkCancellation()
        DispatchQueue.concurrentPerform(iterations: (width + tileWidth - 1) / tileWidth) { tile in
            let inPixels = sourcePixels.pointer
            let outPixels = outputPixels.pointer
            var column = [Float](repeating: 0, count: height)
            var lineShifts = [Double](repeating: 0, count: count)
            for x in (tile * tileWidth)..<min(width, (tile + 1) * tileWidth) {
                let sx = DewarpMapping.sourceX(Double(x) + 0.5, width: width, nodes: horizontal) - 0.5
                if let columns = analysis.textPageColumns, !columns.contains(sx + 0.5) {
                    for y in 0..<height { outPixels[y * width + x] = UInt32.max }
                    continue
                }
                for i in 0..<count { lineShifts[i] = analysis.lineY(i, at: sx + 0.5) - targets[i] }
                Self.columnDisplacement(lineShifts: lineShifts, targets: targets, pitch: analysis.pitch, into: &column)
                let x0 = max(0, min(width - 1, Int(sx.rounded(.down))))
                let x1 = min(width - 1, x0 + 1)
                let wx = Float(max(0, min(1, sx - Double(x0))))
                for y in 0..<height {
                    let sy = Float(y) + column[y]
                    let y0 = Int(sy.rounded(.down)), wy = sy - Float(y0)
                    let r1 = min(height - 1, max(0, y0)) * width
                    if wy < 0.001 {
                        outPixels[y * width + x] = Self.mix(inPixels[r1 + x0], inPixels[r1 + x1], wx)
                        continue
                    }
                    let r0 = min(height - 1, max(0, y0 - 1)) * width
                    let r2 = min(height - 1, max(0, y0 + 1)) * width
                    let r3 = min(height - 1, max(0, y0 + 2)) * width
                    outPixels[y * width + x] = Self.cubic(
                        Self.mix(inPixels[r0 + x0], inPixels[r0 + x1], wx),
                        Self.mix(inPixels[r1 + x0], inPixels[r1 + x1], wx),
                        Self.mix(inPixels[r2 + x0], inPixels[r2 + x1], wx),
                        Self.mix(inPixels[r3 + x0], inPixels[r3 + x1], wx), wy)
                }
            }
        }
        try Task.checkCancellation()
        guard let result = output.makeImage() else { throw ScanError.processingFailed }
        return result
    }

    /// 一列的纵向位移：输出 y 取原图 y + d(y)。行与行之间线性插值；首行之上、末行之下先保持半个行距
    /// （外侧那一行的字有一半在中心线外，不能被拉变形），再渐变到 0，页眉、页边不弯折。
    /// 渐变距离至少是位移的 2 倍：密排文字行距小而位移大时，按一个行距渐变会让映射反向（内容翻转重复）。
    /// 这样 y + d(y) 的斜率在渐变区 ≥ 0.5，整列单调。
    /// 页边很窄（首末行贴着图边）且首行要往上拉（d > 0）或末行要往下拉（d < 0）时，按原长度渐变会让图边那几行原图
    /// 永远采样不到（页码、页眉被裁掉）。这时把保持段和渐变段一起压进实际留白，渐变在图边结束：页边内容压扁但不丢，
    /// 斜率 > 1，仍然单调。反方向（采样落到图外）不丢内容，只是重复边缘一行，按原长度渐变。
    static func columnDisplacement(lineShifts: [Double], targets: [Double], pitch: Double, into column: inout [Float]) {
        let count = targets.count
        guard count > 0 else { for y in column.indices { column[y] = 0 }; return }
        let height = Double(column.count)
        // 留白量到边缘那一行的像素中心（y + 0.5），压缩时渐变正好在它上面归零
        let top = edgeFade(room: targets[0] - 0.5, hold: pitch * 0.5, length: max(pitch, 2 * abs(lineShifts[0])),
                           losesEdge: lineShifts[0] > 0)
        let bottom = edgeFade(room: height - 0.5 - targets[count - 1], hold: pitch * 0.5,
                              length: max(pitch, 2 * abs(lineShifts[count - 1])), losesEdge: lineShifts[count - 1] < 0)
        var i = 0
        for y in column.indices {
            let yy = Double(y) + 0.5
            while i < count && targets[i] < yy { i += 1 }
            let d: Double
            if i == 0 {
                let fade = max(0, min(1, 1 - (targets[0] - yy - top.hold) / top.length))
                d = lineShifts[0] * fade
            } else if i == count {
                let fade = max(0, min(1, 1 - (yy - targets[count - 1] - bottom.hold) / bottom.length))
                d = lineShifts[count - 1] * fade
            } else {
                let t = (yy - targets[i - 1]) / (targets[i] - targets[i - 1])
                d = lineShifts[i - 1] + (lineShifts[i] - lineShifts[i - 1]) * t
            }
            column[y] = Float(d)
        }
    }

    /// 首行之上（或末行之下）的保持段和渐变段长度。留白够、或者渐变不完也不丢内容时按原样；
    /// 否则渐变段至少占留白的一半，两段加起来正好等于留白，渐变在图边结束（d = 0）。
    static func edgeFade(room: Double, hold: Double, length: Double, losesEdge: Bool) -> (hold: Double, length: Double) {
        if !losesEdge || room >= hold + length { return (hold, length) }
        let fade = max(1, min(length, max(room - hold, room * 0.5)))
        return (max(0, room - fade), fade)
    }

    @inline(__always)
    static func cubic(_ p0: UInt32, _ p1: UInt32, _ p2: UInt32, _ p3: UInt32, _ t: Float) -> UInt32 {
        let t2 = t * t, t3 = t2 * t
        let w0 = -0.5 * t3 + t2 - 0.5 * t
        let w1 = 1.5 * t3 - 2.5 * t2 + 1
        let w2 = -1.5 * t3 + 2 * t2 + 0.5 * t
        let w3 = 0.5 * t3 - 0.5 * t2
        var result: UInt32 = 0
        for shift in stride(from: 0, through: 16, by: 8) {
            let a = Float(p0 >> shift & 0xFF), b = Float(p1 >> shift & 0xFF)
            let c = Float(p2 >> shift & 0xFF), d = Float(p3 >> shift & 0xFF)
            let v = w0 * a + w1 * b + w2 * c + w3 * d
            let lo = max(0,min(b-a,b-c)-8) + min(0,max(b-a,b-c)+8)
            let hi = max(0,min(c-d,c-b)-8) + min(0,max(c-d,c-b)+8)
            let signal = t * (1-t) * ((1-t)*lo + t*hi)
            let adjusted = v + max(-10, min(10, signal))
            let bounded = min(max(b,c), max(min(b,c), adjusted))
            result |= UInt32(bounded.rounded()) << shift
        }
        return result | (p1 & 0xFF00_0000)
    }

    @inline(__always)
    static func mix(_ a: UInt32, _ b: UInt32, _ t: Float) -> UInt32 {
        if t <= 0.001 { return a }
        let w1 = UInt32(t * 256), w0 = 256 - w1
        let rb = ((a & 0x00FF_00FF) &* w0 &+ (b & 0x00FF_00FF) &* w1) >> 8 & 0x00FF_00FF
        let ga = ((a >> 8 & 0x00FF_00FF) &* w0 &+ (b >> 8 & 0x00FF_00FF) &* w1) & 0xFF00_FF00
        return rb | ga
    }

    static func boxMean(_ values: [Float], radius: Int) -> [Float] {
        let n = values.count
        var prefix = [Float](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + values[i] }
        return (0..<n).map { i in
            let a = max(0, i - radius), b = min(n, i + radius + 1)
            return (prefix[b] - prefix[a]) / Float(b - a)
        }
    }
}
