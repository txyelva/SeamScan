import CoreGraphics
import Foundation

/// 一组墨迹的倾角估计（投影轮廓最尖锐的方向）。
struct SkewEstimate: Sendable, Equatable {
    /// 度。横排：文字行方向为 (cos θ, sin θ)（y 向下，正值 = 往右下斜）；竖排 / 竖线：列方向为 (−sin θ, cos θ)
    var angle: Double
    /// 最尖锐处的得分比各角度得分中位数高出多少（0 = 没有方向性）
    var contrast: Double
    var count: Int
}

/// 内容驱动的几何补正：文字行 / 版心 / 框线 / 纸边 → 旋转、剪切、梯形透视。
enum PageGeometry {
    /// 投影轮廓的方向性至少要这么强才相信（印刷正文通常 > 1，线稿、照片 < 0.3）
    static let reliableContrast = 0.3
    /// 至少要这么多墨迹点（分析图上）才按文字估方向
    static let minimumInk = 1200
    /// 另一个方向达到这个方向性时一起用（剪切补正）
    static let supportingContrast = 0.18
    /// 关于中心的点集（分析图像素），最多 `limit` 个（等间隔抽取）
    static func points(mask: [Bool], width w: Int, height h: Int, limit: Int = 90_000) -> (points: [SIMD2<Float>], center: SIMD2<Float>) {
        var count = 0
        for v in mask where v { count += 1 }
        let stride = max(1, count / max(1, limit))
        var points: [SIMD2<Float>] = []
        points.reserveCapacity(count / stride + 1)
        let center = SIMD2<Float>(Float(w) / 2, Float(h) / 2)
        var k = 0
        for y in 0..<h {
            for x in 0..<w where mask[y * w + x] {
                if k % stride == 0 { points.append(SIMD2(Float(x) + 0.5, Float(y) + 0.5) - center) }
                k += 1
            }
        }
        return (points, center)
    }

    /// 投影直方图的平方和 / 点数：所有点挤在少数几条线上时最大
    static func score(_ points: [SIMD2<Float>], radians: Double, vertical: Bool, extent: Float) -> Double {
        let s = Float(sin(radians)), c = Float(cos(radians))
        let bins = Int(2 * extent) + 4
        var histogram = [Int32](repeating: 0, count: bins)
        histogram.withUnsafeMutableBufferPointer { hist in
            for p in points {
                let v = vertical ? (p.x * c + p.y * s) : (p.y * c - p.x * s)
                let i = Int(v + extent + 1)
                if i >= 0, i < bins { hist[i] &+= 1 }
            }
        }
        var sum = 0.0
        for n in histogram where n > 0 { sum += Double(n) * Double(n) }
        return sum / Double(max(1, points.count))
    }

    static func estimate(_ points: [SIMD2<Float>], vertical: Bool, around: Double = 0, range: Double = 12,
                         coarseStep: Double = 0.4, extent: Float) -> SkewEstimate? {
        guard points.count >= 200 else { return nil }
        let degrees = Double.pi / 180
        var coarse: [(Double, Double)] = []
        var a = around - range
        while a <= around + range + 1e-9 {
            coarse.append((a, score(points, radians: a * degrees, vertical: vertical, extent: extent)))
            a += coarseStep
        }
        guard let best = coarse.max(by: { $0.1 < $1.1 }) else { return nil }
        let sorted = coarse.map(\.1).sorted()
        let median = sorted[sorted.count / 2]
        var fine: [(Double, Double)] = []
        let step = coarseStep / 10
        var b = best.0 - coarseStep
        while b <= best.0 + coarseStep + 1e-9 {
            fine.append((b, score(points, radians: b * degrees, vertical: vertical, extent: extent)))
            b += step
        }
        guard let index = fine.indices.max(by: { fine[$0].1 < fine[$1].1 }) else { return nil }
        var angle = fine[index].0
        if index > 0, index < fine.count - 1 {
            // 抛物线插值到亚步长
            let y0 = fine[index - 1].1, y1 = fine[index].1, y2 = fine[index + 1].1
            let denominator = y0 - 2 * y1 + y2
            if denominator < 0 { angle += step * max(-0.5, min(0.5, 0.5 * (y0 - y2) / denominator)) }
        }
        return SkewEstimate(angle: angle, contrast: fine[index].1 / max(1e-9, median) - 1, count: points.count)
    }

    struct Plan: Sendable {
        enum Source: String, Sendable { case none, text, edges }
        /// 分析图坐标：原图 → 补正后的画布
        var transform: PageTransform
        var size: (width: Int, height: Int)
        var source: Source
        /// 补正前的倾角（度），nil = 没有可靠的方向
        var skew: Double?
        var keystone: Bool
        var shear: Double
        var vertical: Bool
    }

    /// 墨迹（文字行、框线）优先；墨迹没有方向性时用纸边（四条边都在时按纸边四边形做透视）。
    static func plan(features f: PageFeatures, ink: [Bool], edges: [PageEdge]) -> Plan {
        let w = f.width, h = f.height
        let none = Plan(transform: .identity, size: (w, h), source: .none, skew: nil, keystone: false, shear: 0, vertical: false)
        let (points, center) = Self.points(mask: ink, width: w, height: h)
        let extent = Float((Double(w * w + h * h)).squareRoot() / 2) + 2
        let horizontal = estimate(points, vertical: false, extent: extent)
        let vertical = estimate(points, vertical: true, extent: extent)
        var hOK = horizontal.map { $0.contrast >= reliableContrast } ?? false
        var vOK = vertical.map { $0.contrast >= reliableContrast } ?? false
        // 墨迹太少（模糊、几乎空白）不靠它
        if points.count < minimumInk { hOK = false; vOK = false }
        // 一个方向可靠、另一个方向也有一定方向性（版心边、字列）：两个都用（剪切），横平同时竖直
        if hOK != vOK, let hz = horizontal, let vt = vertical {
            if hOK, vt.contrast >= supportingContrast { vOK = true }
            if vOK, hz.contrast >= supportingContrast { hOK = true }
        }

        guard hOK || vOK else {
            // 插画、封面：先看印刷内容的直边（插画裁切线、版心），再看纸边
            if let block = envelopeAngles(ink, width: w, height: h) {
                let thetaH = block.horizontal ?? block.vertical!, thetaV = block.vertical ?? block.horizontal!
                guard abs(thetaH) >= 0.15 || abs(thetaV) >= 0.15 else {
                    return Plan(transform: .identity, size: (w, h), source: .text, skew: thetaH, keystone: false, shear: 0,
                                vertical: false)
                }
                if let plan = affine(thetaH: thetaH, thetaV: thetaV, width: w, height: h, source: .text, skew: thetaH,
                                     vertical: false) { return plan }
            }
            if let quad = edgeQuad(edges, width: w, height: h), let plan = rectify(quad, width: w, height: h) {
                return plan
            }
            guard let angle = edgeAngle(edges, width: w, height: h), abs(angle) >= 0.15 else { return none }
            return affine(thetaH: angle, thetaV: angle, width: w, height: h, source: .edges, skew: angle, vertical: false) ?? none
        }
        var thetaH: Double, thetaV: Double
        var dominantVertical = false
        if hOK, vOK, let hz = horizontal, let vt = vertical {
            dominantVertical = vt.contrast > hz.contrast
            if abs(hz.angle - vt.angle) <= 0.3 {
                let mean = (hz.angle * hz.contrast + vt.angle * vt.contrast) / (hz.contrast + vt.contrast)
                thetaH = mean; thetaV = mean
            } else if abs(hz.angle - vt.angle) <= 6 {
                thetaH = hz.angle; thetaV = vt.angle
            } else {
                thetaH = dominantVertical ? vt.angle : hz.angle; thetaV = thetaH
            }
        } else if hOK, let hz = horizontal {
            thetaH = hz.angle; thetaV = hz.angle
        } else {
            dominantVertical = true
            thetaH = vertical!.angle; thetaV = thetaH
        }
        let skew = dominantVertical ? thetaV : thetaH
        guard abs(thetaH) <= 12, abs(thetaV) <= 12 else { return none }

        // 梯形：上下两段文字行（左右两段竖线）的倾角不同
        var top: (angle: Double, through: SIMD2<Float>)?, bottom: (angle: Double, through: SIMD2<Float>)?
        var left: (angle: Double, through: SIMD2<Float>)?, right: (angle: Double, through: SIMD2<Float>)?
        if hOK { (top, bottom) = bands(points, vertical: false, around: thetaH, extent: extent) }
        if vOK { (left, right) = bands(points, vertical: true, around: thetaV, extent: extent) }
        guard top != nil || left != nil else {
            guard abs(thetaH) >= 0.15 || abs(thetaV) >= 0.15 else {
                return Plan(transform: .identity, size: (w, h), source: .text, skew: skew, keystone: false, shear: 0,
                            vertical: dominantVertical)
            }
            return affine(thetaH: thetaH, thetaV: thetaV, width: w, height: h, source: .text, skew: skew,
                          vertical: dominantVertical) ?? none
        }

        // 四条线（法向式 p·n = c，p 为绝对坐标）围成内容四边形，映射成矩形
        let rad = Double.pi / 180
        func normalH(_ a: Double) -> SIMD2<Double> { SIMD2(-sin(a * rad), cos(a * rad)) }
        func normalV(_ a: Double) -> SIMD2<Double> { SIMD2(cos(a * rad), sin(a * rad)) }
        let c = SIMD2<Double>(Double(center.x), Double(center.y))
        let pts = points.map { SIMD2<Double>(Double($0.x), Double($0.y)) + c }
        func quantile(_ normal: SIMD2<Double>, _ q: Double) -> Double {
            let v = pts.map { ($0 * normal).sum() }.sorted()
            return v[min(v.count - 1, max(0, Int(Double(v.count) * q)))]
        }
        func line(_ band: (angle: Double, through: SIMD2<Float>)?, fallback: Double, normal: (Double) -> SIMD2<Double>,
                  q: Double) -> (SIMD2<Double>, Double) {
            if let band {
                let n = normal(band.angle)
                return (n, (n * (SIMD2<Double>(Double(band.through.x), Double(band.through.y)) + c)).sum())
            }
            let n = normal(fallback)
            return (n, quantile(n, q))
        }
        let lTop = line(top, fallback: thetaH, normal: normalH, q: 0.1)
        let lBottom = line(bottom, fallback: thetaH, normal: normalH, q: 0.9)
        let lLeft = line(left, fallback: thetaV, normal: normalV, q: 0.1)
        let lRight = line(right, fallback: thetaV, normal: normalV, q: 0.9)
        guard let tl = meet(lTop, lLeft), let tr = meet(lTop, lRight), let br = meet(lBottom, lRight),
              let bl = meet(lBottom, lLeft), var plan = rectify([tl, tr, br, bl], width: w, height: h) else {
            return affine(thetaH: thetaH, thetaV: thetaV, width: w, height: h, source: .text, skew: skew,
                          vertical: dominantVertical) ?? none
        }
        plan.source = .text
        plan.skew = skew
        plan.keystone = true
        plan.shear = thetaV - thetaH
        plan.vertical = dominantVertical
        return plan
    }

    static func meet(_ a: (SIMD2<Double>, Double), _ b: (SIMD2<Double>, Double)) -> (Double, Double)? {
        let det = a.0.x * b.0.y - a.0.y * b.0.x
        guard abs(det) > 1e-9 else { return nil }
        return ((a.1 * b.0.y - b.1 * a.0.y) / det, (a.0.x * b.1 - b.0.x * a.1) / det)
    }

    /// 旋转 + 剪切：横向方向 θh 摆成水平，竖向方向 θv 摆成竖直
    static func affine(thetaH: Double, thetaV: Double, width w: Int, height h: Int, source: Plan.Source, skew: Double?,
                       vertical: Bool) -> Plan? {
        let rad = Double.pi / 180
        // A⁻¹ 的两列 = 输出的 x 轴、y 轴在原图上的方向
        let a = cos(thetaH * rad), b = -sin(thetaV * rad), c = sin(thetaH * rad), d = cos(thetaV * rad)
        let det = a * d - b * c
        guard abs(det) > 0.5 else { return nil }
        let linear = PageTransform(m: [d / det, -b / det, 0, -c / det, a / det, 0, 0, 0, 1])
        let cx = Double(w) / 2, cy = Double(h) / 2
        let centered = PageTransform.translation(cx, cy) * linear * PageTransform.translation(-cx, -cy)
        return canvas(centered, width: w, height: h).map {
            Plan(transform: $0.transform, size: $0.size, source: source, skew: skew, keystone: false,
                 shear: thetaV - thetaH, vertical: vertical)
        }
    }

    /// 四边形 → 矩形（宽高取对边平均）
    static func rectify(_ quad: [(Double, Double)], width w: Int, height h: Int) -> Plan? {
        func dist(_ a: (Double, Double), _ b: (Double, Double)) -> Double { hypot(a.0 - b.0, a.1 - b.1) }
        let (tl, tr, br, bl) = (quad[0], quad[1], quad[2], quad[3])
        let top = dist(tl, tr), bottom = dist(bl, br), left = dist(tl, bl), right = dist(tr, br)
        guard top > Double(w) * 0.1, left > Double(h) * 0.1,
              (0.8...1.25).contains(top / bottom), (0.8...1.25).contains(left / right) else { return nil }
        let qw = (top + bottom) / 2, qh = (left + right) / 2
        guard let transform = PageTransform.mapping(from: quad, to: [(0, 0), (qw, 0), (qw, qh), (0, qh)]),
              let fitted = canvas(transform, width: w, height: h) else { return nil }
        let angle = atan2(tr.1 - tl.1 + br.1 - bl.1, tr.0 - tl.0 + br.0 - bl.0) * 180 / Double.pi
        return Plan(transform: fitted.transform, size: fitted.size, source: .edges, skew: angle, keystone: true, shear: 0,
                    vertical: false)
    }

    /// Refine the body after the primary horizontal geometry pass. Require both
    /// independently fitted margins and enough recognized text to rule out artwork.
    static func residualBodyCorrection(_ raster: PageRaster)
        -> (transform: PageTransform, shear: Double, keystone: Bool)?
    {
        guard let image = raster.makeImage(), let lines = try? ReflowOCR.recognize(image) else { return nil }
        let w = CGFloat(raster.width), h = CGFloat(raster.height)
        let boxes = lines.map { line in
            let box = line.boundingBox
            return CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
        }
        let candidates = boxes.indices.filter {
            lines[$0].confidence >= 0.5 && lines[$0].text.count >= 12 &&
                boxes[$0].width >= w * 0.36 && boxes[$0].width >= boxes[$0].height * 9
        }
        guard candidates.count >= 6,
              let fit = BodyMargins(boxes: boxes, candidates: candidates, canvas: CGSize(width: w, height: h)),
              fit.maxY - fit.minY >= h * 0.16 else { return nil }
        return residualBodyCorrection(fit, canvasHeight: h)
    }

    static func residualBodyCorrection(_ fit: BodyMargins, canvasHeight h: CGFloat)
        -> (transform: PageTransform, shear: Double, keystone: Bool)?
    {
        let left = fit.left.slope
        let right = fit.right.slope
        let threshold = tan(0.4 * Double.pi / 180)
        guard max(abs(left), abs(right)) > threshold, max(abs(left), abs(right)) < 0.13 else { return nil }
        let slope = (left + right) / 2
        if abs(left - right) <= threshold {
            guard abs(slope) > threshold else { return nil }
            let shear = PageTransform(m: [1, -slope, slope * fit.centerY, 0, 1, 0, 0, 0, 1])
            return (shear, atan(slope) * 180 / .pi, false)
        }

        let source: [(Double, Double)] = [
            (fit.left.x + left * (fit.minY - fit.centerY), fit.minY),
            (fit.right.x + right * (fit.minY - fit.centerY), fit.minY),
            (fit.right.x + right * (fit.maxY - fit.centerY), fit.maxY),
            (fit.left.x + left * (fit.maxY - fit.centerY), fit.maxY)
        ]
        let target: [(Double, Double)] = [(fit.left.x, fit.minY), (fit.right.x, fit.minY),
                      (fit.right.x, fit.maxY), (fit.left.x, fit.maxY)]
        guard let transform = PageTransform.mapping(from: source, to: target),
              abs(transform.m[7] * h) < 0.28 else { return nil }
        return (transform, atan(slope) * 180 / .pi, true)
    }

    /// 画布：原图四角变换后的外接框（拉出太多空白时不做）
    static func canvas(_ transform: PageTransform, width w: Int, height h: Int)
        -> (transform: PageTransform, size: (width: Int, height: Int))?
    {
        let corners = [(0.0, 0.0), (Double(w), 0), (Double(w), Double(h)), (0, Double(h))].map { transform.apply($0.0, $0.1) }
        let xs = corners.map(\.0), ys = corners.map(\.1)
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        guard maxX - minX <= Double(w) * 1.35, maxY - minY <= Double(h) * 1.35,
              maxX - minX >= Double(w) * 0.6, maxY - minY >= Double(h) * 0.6 else { return nil }
        return (PageTransform.translation(-minX, -minY) * transform,
                (Int((maxX - minX).rounded()), Int((maxY - minY).rounded())))
    }

    /// 四条边都有背景证据时，纸边围成的四边形（左上、右上、右下、左下）
    static func edgeQuad(_ edges: [PageEdge], width w: Int, height h: Int) -> [(Double, Double)]? {
        var lines: [PageEdge.Side: (SIMD2<Double>, Double)] = [:]
        let right = Double(w) - 1, bottom = Double(h) - 1
        for edge in edges where edge.hasEvidence && edge.coverage >= 0.3 {
            guard let l = edge.line else { continue }
            // 化成 n·p = c
            switch edge.side {
            case .left: lines[.left] = (SIMD2(1, -l.b), l.a)                 // x − b·y = a
            case .right: lines[.right] = (SIMD2(1, l.b), right - l.a)        // x + b·y = W − a
            case .top: lines[.top] = (SIMD2(-l.b, 1), l.a)                   // y − b·x = a
            case .bottom: lines[.bottom] = (SIMD2(l.b, 1), bottom - l.a)     // y + b·x = H − a
            }
        }
        guard let t = lines[.top], let b = lines[.bottom], let l = lines[.left], let r = lines[.right],
              let tl = meet(t, l), let tr = meet(t, r), let br = meet(b, r), let bl = meet(b, l)
        else { return nil }
        return [tl, tr, br, bl]
    }
    /// 上下（左右）两段各估一次倾角；差 0.3°–5° 并且两段都可靠时当作梯形，否则 nil
    static func bands(_ points: [SIMD2<Float>], vertical: Bool, around: Double, extent: Float)
        -> ((angle: Double, through: SIMD2<Float>)?, (angle: Double, through: SIMD2<Float>)?)
    {
        let rad = around * Double.pi / 180
        let s = Float(sin(rad)), c = Float(cos(rad))
        let keyed = points.map { p in (vertical ? (p.x * c + p.y * s) : (p.y * c - p.x * s), p) }.sorted { $0.0 < $1.0 }
        let third = keyed.count / 3
        guard third >= 400 else { return (nil, nil) }
        let first = keyed[..<third].map(\.1), last = keyed[(keyed.count - third)...].map(\.1)
        guard let a = estimate(first, vertical: vertical, around: around, range: 3, coarseStep: 0.2, extent: extent),
              let b = estimate(last, vertical: vertical, around: around, range: 3, coarseStep: 0.2, extent: extent),
              a.contrast >= reliableContrast * 0.7, b.contrast >= reliableContrast * 0.7,
              (0.3...5).contains(abs(a.angle - b.angle)) else { return (nil, nil) }
        func centroid(_ p: [SIMD2<Float>]) -> SIMD2<Float> { p.reduce(SIMD2<Float>(0, 0), +) / Float(p.count) }
        return ((a.angle, centroid(first)), (b.angle, centroid(last)))
    }

    /// 纸边给出的倾角（度）。只用覆盖整条边 40% 以上、外侧确实是背景的边；几条边差太多时不用
    static func edgeAngle(_ edges: [PageEdge], width: Int, height: Int) -> Double? {
        var votes: [(angle: Double, weight: Double)] = []
        for edge in edges where edge.hasEvidence && edge.coverage >= 0.4 {
            guard let line = edge.line else { continue }
            let a = atan(line.b) * 180 / Double.pi
            let angle: Double = switch edge.side {
            case .left: -a
            case .right: a
            case .top: a
            case .bottom: -a
            }
            votes.append((angle, edge.coverage))
        }
        guard !votes.isEmpty else { return nil }
        let angles = votes.map(\.angle)
        guard (angles.max()! - angles.min()!) <= 1.5 else {
            let best = votes.max { $0.weight < $1.weight }!
            return best.weight >= 0.6 && abs(best.angle) <= 10 ? best.angle : nil
        }
        let total = votes.reduce(0) { $0 + $1.weight }
        let angle = votes.reduce(0) { $0 + $1.angle * $1.weight } / total
        return abs(angle) <= 10 ? angle : nil
    }

    /// 印刷内容块的直边（插画的裁切线、整齐的版心）：每列（行）从外往里第一个墨迹点，RANSAC 找直线。
    /// 返回横向（上 / 下边）和竖向（左 / 右边）的倾角，都没有时 nil
    static func envelopeAngles(_ ink: [Bool], width w: Int, height h: Int) -> (horizontal: Double?, vertical: Double?)? {
        var horizontal: [(angle: Double, support: Double)] = [], vertical: [(angle: Double, support: Double)] = []
        for side in PageEdge.Side.allCases {
            let length = PageEdge.length(side, width: w, height: h), across = PageEdge.across(side, width: w, height: h)
            var samples: [(Double, Double)] = []
            for t in 0..<length {
                for d in 0..<(across / 2) {
                    let p = PageEdge.point(side, t: t, depth: d, width: w, height: h)
                    if ink[p.y * w + p.x] { samples.append((Double(t), Double(d))); break }
                }
            }
            guard samples.count >= length / 5 else { continue }
            let tolerance = max(2.0, Double(across) * 0.004)
            var rng = SplitMix(seed: UInt64(side.rawValue + 11))
            var best: [(Double, Double)] = []
            for _ in 0..<200 {
                let a = samples[Int(rng.next() % UInt64(samples.count))], b = samples[Int(rng.next() % UInt64(samples.count))]
                guard abs(a.0 - b.0) >= Double(length) * 0.1 else { continue }
                let slope = (b.1 - a.1) / (b.0 - a.0)
                guard abs(slope) <= 0.2 else { continue }
                let inliers = samples.filter { abs($0.1 - (a.1 + slope * ($0.0 - a.0))) <= tolerance }
                if inliers.count > best.count { best = inliers }
            }
            guard best.count >= length * 3 / 10, let first = best.map(\.0).min(), let last = best.map(\.0).max(),
                  last - first >= Double(length) * 0.4, let line = PageEdge.leastSquares(best) else { continue }
            let a = atan(line.b) * 180 / Double.pi
            switch side {
            case .left: vertical.append((-a, Double(best.count)))
            case .right: vertical.append((a, Double(best.count)))
            case .top: horizontal.append((a, Double(best.count)))
            case .bottom: horizontal.append((-a, Double(best.count)))
            }
        }
        func combine(_ v: [(angle: Double, support: Double)]) -> Double? {
            guard !v.isEmpty else { return nil }
            if v.count == 2, abs(v[0].angle - v[1].angle) > 1 { return v.max { $0.support < $1.support }!.angle }
            return v.reduce(0) { $0 + $1.angle * $1.support } / v.reduce(0) { $0 + $1.support }
        }
        let hz = combine(horizontal), vt = combine(vertical)
        guard hz != nil || vt != nil else { return nil }
        if let hz, let vt, abs(hz - vt) > 6 { return nil }
        if let hz, abs(hz) > 10 { return nil }
        if let vt, abs(vt) > 10 { return nil }
        return (hz, vt)
    }

    // MARK: - 比例（字形宽高比）

    /// 横排汉字的「字距 / 字高」。汉字字身是方的：透视压扁或拉瘦时这个比值偏离印刷时的值。
    /// 返回中位数和参与的行数；行太少、字距不规则（西文）时 nil。
    static func glyphAspect(ink: [Bool], width w: Int, height h: Int) -> (ratio: Double, lines: Int)? {
        var rowCounts = [Float](repeating: 0, count: h)
        for y in 0..<h { var n = 0; for x in 0..<w where ink[y * w + x] { n += 1 }; rowCounts[y] = Float(n) }
        let smooth = Dewarp.boxMean(rowCounts, radius: 1)
        guard let peak = smooth.max(), peak > 0 else { return nil }
        var ratios: [Double] = []
        var y = 0
        while y < h {
            guard smooth[y] > peak * 0.12 else { y += 1; continue }
            let start = y
            while y < h, smooth[y] > peak * 0.12 { y += 1 }
            let bandHeight = y - start
            guard (6...80).contains(bandHeight) else { continue }
            // 字高：这一行行投影降到行内平均值一半的上下沿（亚像素）。分辨率高低、笔画虚实都不太影响
            let level = rowCounts[start..<y].reduce(0, +) / Float(bandHeight) * 0.5
            var top = Double(start), bottom = Double(y)
            if let i = (start..<y).first(where: { rowCounts[$0] >= level }) {
                let before = i > 0 ? rowCounts[i - 1] : 0
                top = Double(i) - Double((rowCounts[i] - level) / max(1e-3, rowCounts[i] - before))
            }
            if let i = (start..<y).last(where: { rowCounts[$0] >= level }) {
                let after = i + 1 < h ? rowCounts[i + 1] : 0
                bottom = Double(i + 1) + Double((rowCounts[i] - level) / max(1e-3, rowCounts[i] - after))
            }
            let glyphHeight = bottom - top
            guard glyphHeight >= 5 else { continue }
            // 这一行的列投影（有墨的列 = 1）
            var columns = [Float](repeating: 0, count: w)
            var first = w, last = -1
            for x in 0..<w {
                var any = false
                for yy in start..<y where ink[yy * w + x] { any = true; break }
                if any { columns[x] = 1; first = min(first, x); last = max(last, x) }
            }
            let span = last - first
            guard span > bandHeight * 6 else { continue }
            let segment = Array(columns[first...last])
            let mean = segment.reduce(0, +) / Float(segment.count)
            let centered = segment.map { $0 - mean }
            let zero = centered.reduce(0) { $0 + $1 * $1 }
            guard zero > 0 else { continue }
            let lo = max(2, Int(Double(bandHeight) * 0.6)), hi = min(segment.count / 3, Int(Double(bandHeight) * 1.8))
            guard hi > lo + 2 else { continue }
            var bestLag = 0, bestValue: Float = 0
            var values = [Float](repeating: 0, count: hi + 2)
            for lag in (lo - 1)...(hi + 1) {
                var s: Float = 0
                for i in 0..<(centered.count - lag) { s += centered[i] * centered[i + lag] }
                values[lag] = s / zero
            }
            for lag in lo...hi where values[lag] > bestValue && values[lag] >= values[lag - 1] && values[lag] >= values[lag + 1] {
                bestValue = values[lag]; bestLag = lag
            }
            guard bestLag > 0, bestValue >= 0.3 else { continue }
            // 亚像素峰值
            let y0 = values[bestLag - 1], y1 = values[bestLag], y2 = values[bestLag + 1]
            let d = y0 - 2 * y1 + y2
            let lag = Double(bestLag) + (d < 0 ? Double(0.5 * (y0 - y2) / d) : 0)
            ratios.append(lag / glyphHeight)
        }
        guard ratios.count >= 8 else { return nil }
        ratios.sort()
        let median = ratios[ratios.count / 2]
        let q1 = ratios[ratios.count / 4], q3 = ratios[ratios.count * 3 / 4]
        guard (q3 - q1) / median <= 0.08 else { return nil }
        return (median, ratios.count)
    }
}
