import CoreGraphics
import Foundation

/// 书页 / 单张纸的页面检测（自研相机实时取景 + 拍照后复核共用）。
///
/// 做法（坐标都在下采样后的分析图上，像素、原点左上）：
/// 1. **特征**：对 RGB 做灰度闭运算（先膨胀再腐蚀）抹掉文字，算梯度；「纸感」来自亮度和低饱和度。
///    纸感用 Otsu 阈值分出纸面，取最大、最靠中间的连通区域作为「这本书 / 这张纸」。
/// 2. **外框**：按梯度方向投票的霍夫变换找近竖直、近水平的直线（加上画面四条边），
///    两两组合成四边形，按「四条边的边缘支持」×「与纸面区域的重合度（F1）」打分。
///    系统相机那种被画内高对比插画（山脊、人物）吸走的问题在这里被压住：插画内部的线条
///    围不出一个和纸面区域重合的四边形。
///    深色、彩色主体可用四周连续的 RGB 梯度形成外框，无需白纸区域，也不搜索中缝。
/// 3. **贴边**：书页上下边是弯的，直线只能贴住中间。每条边沿法线找纸面边界，
///    角点取两条相邻边**靠近这个角的一段**的切线交点。
/// 4. **中缝**：把外框透视拉正，在 12%–88% 宽度内搜索一条近竖直的线（上下端可以各自偏移），
///    沿线逐行看「暗谷」（书脊阴影 / 折痕）或「明暗台阶」（插画页接白页），
///    要求从上到下大部分行成立、上下页边处也成立、线上没有横穿的文字。
/// 5. **单页模式**：找到可靠中缝时，以中缝为一条页边，取更完整的那一页；否则外框就是页面。
///    **双页模式**：外框 + 中缝。外框内没有中缝（另一页是全出血插画、不像纸）时，
///    尝试从外框的左或右边向外再接一页：那条边就是中缝。
public struct BookPageDetector: Sendable {
    /// 分析图的长边像素数。实时取景用 256，拍照后复核用 320。
    public var analysisLongSide: Int
    /// 外框可信度低于这个值时报告 `.lowConfidence`
    public var foundThreshold = 0.55
    /// 外框可信度低于这个值时报告 `.notFound`
    public var minimumThreshold = 0.35
    /// 中缝可信度 ≥ 这个值才在单页模式下拆页
    public var gutterThreshold = 0.35

    public init(analysisLongSide: Int = 320) {
        self.analysisLongSide = analysisLongSide
    }

    /// 实时取景用的配置（更小的分析图）。
    public static let live = BookPageDetector(analysisLongSide: 256)

    public func detect(_ image: CGImage, mode: ScanCaptureMode) -> PageDetection {
        guard let frame = AnalysisFrame(image: image, longSide: analysisLongSide) else { return .notFound(mode) }
        return detect(frame, mode: mode)
    }

    /// 直接分析相机的 BGRA 像素（`kCVPixelFormatType_32BGRA`）。内部按面积平均下采样，不保留原帧。
    public func detect(bgra base: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int,
                       mode: ScanCaptureMode) -> PageDetection {
        guard let frame = AnalysisFrame(bgra: base, width: width, height: height, bytesPerRow: bytesPerRow,
                                        longSide: analysisLongSide) else { return .notFound(mode) }
        return detect(frame, mode: mode)
    }

    func detect(_ frame: AnalysisFrame, mode: ScanCaptureMode) -> PageDetection {
        let result = analyze(frame, mode: mode)
        return result.detection(mode: mode, detector: self)
    }

    /// 两种模式都算出来（测试、可视化对比用）。
    func analyze(_ frame: AnalysisFrame, mode: ScanCaptureMode? = nil) -> Analysis {
        let analyzer = PageAnalyzer(frame: frame)
        return analyzer.run(gutterThreshold: gutterThreshold, foundThreshold: foundThreshold, mode: mode)
    }

    struct Analysis {
        var width: Int
        var height: Int
        /// 外框（已贴边）及其得分
        var outer: [CGPoint]?
        var outerScore: Double
        var outerBorders: [Bool]
        /// 外框内的中缝（像素坐标）
        var gutter: (top: CGPoint, bottom: CGPoint)?
        var gutterConfidence: Double
        /// 单页模式的结果
        var single: [CGPoint]?
        var singleGutter: (top: CGPoint, bottom: CGPoint)?
        var singleScore: Double?
        /// 双页模式的外框和中缝（接页之后）
        var spread: [CGPoint]?
        var spreadGutter: (top: CGPoint, bottom: CGPoint)?
        var spreadGutterConfidence: Double

        func normalized(_ points: [CGPoint]) -> DocumentQuad {
            let w = CGFloat(max(1, width - 1)), h = CGFloat(max(1, height - 1))
            let corners = points.map { CGPoint(x: min(1, max(0, $0.x / w)), y: min(1, max(0, 1 - $0.y / h))) }
            return DocumentQuad(corners: corners)
        }

        func normalized(_ line: (top: CGPoint, bottom: CGPoint)) -> GutterLine {
            let q = normalized([line.top, line.bottom, line.bottom, line.top])
            return GutterLine(top: q.topLeft, bottom: q.topRight)
        }

        func detection(mode: ScanCaptureMode, detector: BookPageDetector) -> PageDetection {
            guard outer != nil else { return .notFound(mode) }
            let score = mode == .singlePage ? singleScore ?? outerScore : outerScore
            let confidence = min(1, max(0, score))
            let status: PageDetection.Status = confidence >= detector.foundThreshold ? .found
                : confidence >= detector.minimumThreshold ? .lowConfidence : .notFound
            switch mode {
            case .singlePage:
                guard let single else { return .notFound(mode) }
                let quad = normalized(single)
                guard quad.isValid else { return .notFound(mode) }
                return PageDetection(mode: mode, quad: quad, gutter: singleGutter.map(normalized),
                                     confidence: confidence, gutterConfidence: singleGutter == nil ? 0 : gutterConfidence,
                                     status: status)
            case .bookSpread:
                guard let spread else { return .notFound(mode) }
                let quad = normalized(spread)
                guard quad.isValid else { return .notFound(mode) }
                var gutter = spreadGutter.map(normalized)
                var gutterConfidence = spreadGutterConfidence
                if let line = gutter, quad.split(at: line).count != 2 { gutter = nil }
                if gutter == nil { gutterConfidence = 0 }
                return PageDetection(mode: mode, quad: quad, gutter: gutter, confidence: confidence,
                                     gutterConfidence: gutterConfidence, status: status)
            }
        }
    }
}

// MARK: - 分析图

/// 下采样后的 RGB（0...255，行从上到下）。
struct AnalysisFrame {
    var width: Int
    var height: Int
    var r: [Float]
    var g: [Float]
    var b: [Float]

    init(width: Int, height: Int, r: [Float], g: [Float], b: [Float]) {
        self.width = width; self.height = height; self.r = r; self.g = g; self.b = b
    }

    static func size(width: Int, height: Int, longSide: Int) -> (Int, Int) {
        let scale = min(1, Double(longSide) / Double(max(width, height)))
        return (max(16, Int((Double(width) * scale).rounded())), max(16, Int((Double(height) * scale).rounded())))
    }

    init?(image: CGImage, longSide: Int) {
        guard image.width >= 16, image.height >= 16 else { return nil }
        let (w, h) = Self.size(width: image.width, height: image.height, longSide: longSide)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = ctx.data
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var r = [Float](repeating: 0, count: w * h), g = r, b = r
        for i in 0..<(w * h) {
            r[i] = Float(px[i * 4]); g[i] = Float(px[i * 4 + 1]); b[i] = Float(px[i * 4 + 2])
        }
        self.init(width: w, height: h, r: r, g: g, b: b)
    }

    init?(bgra base: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int, longSide: Int) {
        guard width >= 16, height >= 16 else { return nil }
        let (w, h) = Self.size(width: width, height: height, longSide: longSide)
        var r = [Float](repeating: 0, count: w * h), g = r, b = r
        let src = base.assumingMemoryBound(to: UInt8.self)
        // 面积平均：每个分析像素取它覆盖的源像素块（最多 4×4 个采样点，够平滑又不读全帧）
        let fx = Double(width) / Double(w), fy = Double(height) / Double(h)
        let taps = 4
        for y in 0..<h {
            for x in 0..<w {
                var sr: Float = 0, sg: Float = 0, sb: Float = 0
                for ty in 0..<taps {
                    let sy = min(height - 1, Int((Double(y) + (Double(ty) + 0.5) / Double(taps)) * fy))
                    let row = src + sy * bytesPerRow
                    for tx in 0..<taps {
                        let sx = min(width - 1, Int((Double(x) + (Double(tx) + 0.5) / Double(taps)) * fx))
                        let p = row + sx * 4
                        sb += Float(p[0]); sg += Float(p[1]); sr += Float(p[2])
                    }
                }
                let n = Float(taps * taps)
                r[y * w + x] = sr / n; g[y * w + x] = sg / n; b[y * w + x] = sb / n
            }
        }
        self.init(width: w, height: h, r: r, g: g, b: b)
    }
}

// MARK: - 分析

struct PageLine {
    /// 法线角（弧度）和距离：x·cosθ + y·sinθ = ρ
    var theta: Double
    var rho: Double
    /// 画面边界（物体超出画面时用它当页边）
    var isBorder: Bool

    var point: CGPoint { CGPoint(x: rho * cos(theta), y: rho * sin(theta)) }
    var direction: CGVector { CGVector(dx: -sin(theta), dy: cos(theta)) }

    func x(atY y: Double) -> Double { (rho - y * sin(theta)) / cos(theta) }
    func y(atX x: Double) -> Double { (rho - x * cos(theta)) / sin(theta) }
}

final class PageAnalyzer {
    let w: Int
    let h: Int
    let rgb: [[Float]]
    /// 原始亮度
    var luma: [Float]
    /// 闭运算后的 RGB 与亮度（抹掉文字）
    var cr: [Float], cg: [Float], cb: [Float]
    var closedLuma: [Float]
    /// 纸感
    var paperness: [Float]
    var gx: [Float], gy: [Float], mag: [Float]
    /// 软纸面掩码（只保留主连通区域）
    var paperSoft: [Float]
    var mainComponent: [Bool]
    var componentArea: Double
    var verticalLines: [PageLine] = []
    var horizontalLines: [PageLine] = []
    private var sideCache: [SideKey: Double] = [:]
    private var appearanceCache: [SideKey: EdgeAppearance] = [:]

    struct SideKey: Hashable {
        var kind: UInt8
        var line: Int
        var a: Int
        var b: Int
    }

    init(frame: AnalysisFrame) {
        let w = frame.width, h = frame.height
        self.w = w; self.h = h
        self.rgb = [frame.r, frame.g, frame.b]
        let n = w * h
        var luma = [Float](repeating: 0, count: n)
        for i in 0..<n { luma[i] = 0.299 * frame.r[i] + 0.587 * frame.g[i] + 0.114 * frame.b[i] }
        let cr = Self.box3(Self.closing(frame.r, w: w, h: h, radius: 2), w: w, h: h)
        let cg = Self.box3(Self.closing(frame.g, w: w, h: h, radius: 2), w: w, h: h)
        let cb = Self.box3(Self.closing(frame.b, w: w, h: h, radius: 2), w: w, h: h)
        var closedLuma = [Float](repeating: 0, count: n)
        var saturation = [Float](repeating: 0, count: n)
        for i in 0..<n {
            closedLuma[i] = 0.299 * cr[i] + 0.587 * cg[i] + 0.114 * cb[i]
            let mx = max(cr[i], cg[i], cb[i]), mn = min(cr[i], cg[i], cb[i])
            saturation[i] = (mx - mn) / max(mx, 1)
        }
        let reference = max(1, Self.percentile(closedLuma, 0.95))
        var paperness = [Float](repeating: 0, count: n)
        for i in 0..<n { paperness[i] = min(max(closedLuma[i] / reference, 0), 1.1) - 1.3 * saturation[i] }

        // 梯度：三个通道里取幅值最大的那个
        var gx = [Float](repeating: 0, count: n), gy = gx, mag = gx
        let channels = [cr, cg, cb]
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                var best: Float = -1, bx: Float = 0, by: Float = 0
                for c in channels {
                    let dx = ((c[i + 1] - c[i - 1]) * 2 + (c[i - w + 1] - c[i - w - 1]) + (c[i + w + 1] - c[i + w - 1])) / 8
                    let dy = ((c[i + w] - c[i - w]) * 2 + (c[i + w - 1] - c[i - w - 1]) + (c[i + w + 1] - c[i - w + 1])) / 8
                    let m = dx * dx + dy * dy
                    if m > best { best = m; bx = dx; by = dy }
                }
                gx[i] = bx; gy[i] = by; mag[i] = best.squareRoot()
            }
        }

        // 纸面：Otsu 阈值（夹在 0.4...0.6），取最大、最靠中间的连通区域
        let threshold = min(0.6, max(0.4, Self.otsu(paperness)))
        let component = Self.mainComponent(paperness.map { $0 > threshold }, w: w, h: h)
        let softAll = paperness.map { min(1, max(0, ($0 - threshold) / 0.12 + 0.5)) }
        var soft = [Float](repeating: 0, count: n)
        var count = 0
        for i in 0..<n where component[i] {
            count += 1
            soft[i] = softAll[i]
        }
        self.luma = luma
        self.cr = cr; self.cg = cg; self.cb = cb
        self.closedLuma = closedLuma
        self.paperness = paperness
        self.gx = gx; self.gy = gy; self.mag = mag
        self.mainComponent = component
        self.paperSoft = soft
        self.softPaperAll = softAll
        self.componentArea = Double(max(1, count))
        verticalLines = houghLines(vertical: true)
        horizontalLines = houghLines(vertical: false)
    }

    /// 软纸面掩码（整张图，贴边时用）
    var softPaperAll: [Float] = []

    // MARK: 基础滤波

    static func closing(_ a: [Float], w: Int, h: Int, radius: Int) -> [Float] {
        var t = rank(a, w: w, h: h, radius: radius, horizontal: true, maximum: true)
        t = rank(t, w: w, h: h, radius: radius, horizontal: false, maximum: true)
        t = rank(t, w: w, h: h, radius: radius, horizontal: true, maximum: false)
        return rank(t, w: w, h: h, radius: radius, horizontal: false, maximum: false)
    }

    static func rank(_ a: [Float], w: Int, h: Int, radius: Int, horizontal: Bool, maximum: Bool) -> [Float] {
        var out = a
        a.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    for x in 0..<w {
                        var v = src[y * w + x]
                        for k in 1...radius {
                            if horizontal {
                                let l = src[y * w + max(0, x - k)], r = src[y * w + min(w - 1, x + k)]
                                v = maximum ? max(v, l, r) : min(v, l, r)
                            } else {
                                let u = src[max(0, y - k) * w + x], d = src[min(h - 1, y + k) * w + x]
                                v = maximum ? max(v, u, d) : min(v, u, d)
                            }
                        }
                        dst[y * w + x] = v
                    }
                }
            }
        }
        return out
    }

    static func box3(_ a: [Float], w: Int, h: Int) -> [Float] {
        boxFilter(boxFilter(a, w: w, h: h, radius: 1, horizontal: true), w: w, h: h, radius: 1, horizontal: false)
    }

    static func boxFilter(_ a: [Float], w: Int, h: Int, radius: Int, horizontal: Bool) -> [Float] {
        guard radius > 0 else { return a }
        var out = a
        let norm = 1 / Float(2 * radius + 1)
        a.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    for x in 0..<w {
                        var s: Float = 0
                        for k in -radius...radius {
                            s += horizontal ? src[y * w + min(w - 1, max(0, x + k))] : src[min(h - 1, max(0, y + k)) * w + x]
                        }
                        dst[y * w + x] = s * norm
                    }
                }
            }
        }
        return out
    }

    static func percentile(_ values: [Float], _ q: Double) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * q))]
    }

    static func otsu(_ values: [Float], bins: Int = 64) -> Float {
        guard let lo = values.min(), let hi = values.max(), hi > lo else { return 0.5 }
        var hist = [Double](repeating: 0, count: bins)
        let span = (hi - lo) * 1.000001
        for v in values { hist[min(bins - 1, Int((v - lo) / span * Float(bins)))] += 1 }
        let total = Double(values.count)
        var best = -1.0, threshold = (lo + hi) / 2
        for i in 1..<bins {
            var w0 = 0.0, m0 = 0.0, w1 = 0.0, m1 = 0.0
            for j in 0..<bins {
                let c = Double(lo) + (Double(j) + 0.5) * Double(span) / Double(bins)
                if j < i { w0 += hist[j]; m0 += hist[j] * c } else { w1 += hist[j]; m1 += hist[j] * c }
            }
            guard w0 > 0, w1 > 0 else { continue }
            let v = (w0 / total) * (w1 / total) * pow(m0 / w0 - m1 / w1, 2)
            if v > best { best = v; threshold = Float(Double(lo) + Double(i) * Double(span) / Double(bins)) }
        }
        return threshold
    }

    static func mainComponent(_ mask: [Bool], w: Int, h: Int) -> [Bool] {
        var label = [Int32](repeating: 0, count: w * h)
        var next: Int32 = 0
        var bestScore = 0.0, bestLabel: Int32 = 0
        var stack: [Int] = []
        let cx = Double(w) / 2, cy = Double(h) / 2, reach = hypot(cx, cy)
        for start in 0..<(w * h) where mask[start] && label[start] == 0 {
            next += 1
            label[start] = next
            stack.append(start)
            var count = 0, sx = 0.0, sy = 0.0
            while let i = stack.popLast() {
                count += 1
                let x = i % w, y = i / w
                sx += Double(x); sy += Double(y)
                if x > 0, mask[i - 1], label[i - 1] == 0 { label[i - 1] = next; stack.append(i - 1) }
                if x < w - 1, mask[i + 1], label[i + 1] == 0 { label[i + 1] = next; stack.append(i + 1) }
                if y > 0, mask[i - w], label[i - w] == 0 { label[i - w] = next; stack.append(i - w) }
                if y < h - 1, mask[i + w], label[i + w] == 0 { label[i + w] = next; stack.append(i + w) }
            }
            let d = hypot(sx / Double(count) - cx, sy / Double(count) - cy) / reach
            let score = Double(count) * (1 - 0.5 * d)
            if score > bestScore { bestScore = score; bestLabel = next }
        }
        return label.map { $0 == bestLabel && bestLabel != 0 }
    }

    @inline(__always)
    func sample(_ a: [Float], _ x: Double, _ y: Double) -> Float {
        let xi = min(w - 1, max(0, Int((x).rounded())))
        let yi = min(h - 1, max(0, Int((y).rounded())))
        return a[yi * w + xi]
    }

    // MARK: 直线

    struct Gradients {
        var x: [Float]
        var y: [Float]
        var magnitude: [Float]
    }

    /// 原始亮度保留印刷封面暗边上很细的过渡。只让窄梯度峰投票，避免一整片反光压过页边。
    func rawContourGradients() -> Gradients {
        var dx = [Float](repeating: 0, count: w * h), dy = dx, strength = dx
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                dx[i] = ((luma[i + 1] - luma[i - 1]) * 2 + luma[i - w + 1] - luma[i - w - 1]
                         + luma[i + w + 1] - luma[i + w - 1]) / 8
                dy[i] = ((luma[i + w] - luma[i - w]) * 2 + luma[i + w - 1] - luma[i - w - 1]
                         + luma[i + w + 1] - luma[i - w + 1]) / 8
                strength[i] = (dx[i] * dx[i] + dy[i] * dy[i]).squareRoot()
            }
        }
        var peaks = strength
        for i in strength.indices where strength[i] > 0 {
            let offset = abs(dx[i]) >= abs(dy[i]) ? 1 : w
            if strength[i] < strength[i - offset] || strength[i] <= strength[i + offset] { peaks[i] = 0 }
        }
        return Gradients(x: dx, y: dy, magnitude: peaks)
    }

    func houghLines(vertical: Bool, outerGradient: Gradients? = nil) -> [PageLine] {
        let degrees = vertical ? Array(-40...40) : Array(50...130)
        let thetas = degrees.map { Double($0) * .pi / 180 }
        let diag = Int(hypot(Double(w), Double(h))) + 2
        let bins = 2 * diag + 1
        var acc = [Float](repeating: 0, count: thetas.count * bins)
        let cosT = thetas.map { cos($0) }, sinT = thetas.map { sin($0) }
        let gate = 10.0 * .pi / 180
        let magnitude = outerGradient?.magnitude ?? mag
        let gx = outerGradient?.x ?? gx, gy = outerGradient?.y ?? gy
        let threshold: Float = outerGradient == nil ? 5 : 2.5
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let m = magnitude[i]
                guard m > threshold else { continue }
                let weight = outerGradient == nil ? min(m, 40) : min(m, 12)
                var phi = atan2(Double(gy[i]), Double(gx[i]))
                // 法线方向只看 0...π
                if phi < 0 { phi += .pi }
                let angle = vertical && phi > .pi / 2 ? phi - .pi : phi
                let bin = Int((angle * 180 / .pi).rounded()) - degrees[0]
                let start = max(0, bin - 10), end = min(thetas.count - 1, bin + 10)
                guard start <= end else { continue }
                for t in start...end {
                    var d = abs(phi - (thetas[t] < 0 ? thetas[t] + .pi : thetas[t]))
                    if d > .pi / 2 { d = .pi - d }
                    guard d < gate else { continue }
                    let rho = Int((Double(x) * cosT[t] + Double(y) * sinT[t]).rounded()) + diag
                    acc[t * bins + rho] += weight
                }
            }
        }
        // 3×3 平滑
        var smooth = acc
        for t in thetas.indices {
            for r in 0..<bins {
                var s: Float = 0
                for dt in -1...1 {
                    let tt = t + dt
                    guard tt >= 0, tt < thetas.count else { continue }
                    for dr in -1...1 {
                        let rr = r + dr
                        guard rr >= 0, rr < bins else { continue }
                        s += acc[tt * bins + rr]
                    }
                }
                smooth[t * bins + r] = s / 9
            }
        }
        var lines: [PageLine] = []
        func takePeak(where accepts: (PageLine) -> Bool) -> Bool {
            var best: Float = 0, bt = 0, br = 0
            for i in smooth.indices where smooth[i] > best {
                let line = PageLine(theta: thetas[i / bins], rho: Double(i % bins - diag), isBorder: false)
                guard accepts(line) else { continue }
                best = smooth[i]; bt = i / bins; br = i % bins
            }
            guard best > 0 else { return false }
            lines.append(PageLine(theta: thetas[bt], rho: Double(br - diag), isBorder: false))
            for t in max(0, bt - 5)...min(thetas.count - 1, bt + 5) {
                for r in max(0, br - 5)...min(bins - 1, br + 5) { smooth[t * bins + r] = 0 }
            }
            return true
        }
        if outerGradient != nil {
            // 弱封面边缘靠近取景边时，给它留几个名额，避免全部被封面大字占满。
            for nearStart in [true, false] {
                for _ in 0..<4 {
                    let found = takePeak { line in
                        let position = vertical ? line.x(atY: Double(h) / 2) / Double(w)
                            : line.y(atX: Double(w) / 2) / Double(h)
                        let inset = nearStart ? position : 1 - position
                        return inset >= 0.015 && inset <= (vertical ? 0.18 : 0.25)
                    }
                    if !found { break }
                }
            }
            return lines
        }
        for _ in 0..<12 {
            if !takePeak(where: { _ in true }) { break }
        }
        // 去掉贴着画面边缘的线（画面边由下面的边界线代替）
        let extent = Double(vertical ? w - 1 : h - 1)
        lines.removeAll { line in
            let skew = vertical ? abs(sin(line.theta)) : abs(cos(line.theta))
            return skew <= 0.06 && (abs(line.rho) < 4 || abs(abs(line.rho) - extent) < 4)
        }
        if vertical {
            lines.append(PageLine(theta: 0, rho: 0, isBorder: true))
            lines.append(PageLine(theta: 0, rho: Double(w - 1), isBorder: true))
        } else {
            lines.append(PageLine(theta: .pi / 2, rho: 0, isBorder: true))
            lines.append(PageLine(theta: .pi / 2, rho: Double(h - 1), isBorder: true))
        }
        return lines
    }

    static func intersect(_ a: PageLine, _ b: PageLine) -> CGPoint? {
        let (c1, s1, c2, s2) = (cos(a.theta), sin(a.theta), cos(b.theta), sin(b.theta))
        let det = c1 * s2 - s1 * c2
        guard abs(det) > 1e-6 else { return nil }
        return CGPoint(x: (a.rho * s2 - s1 * b.rho) / det, y: (c1 * b.rho - a.rho * c2) / det)
    }

    // MARK: 打分

    /// 页边的边缘支持：沿边取样，在 ±4 像素的法线范围内找垂直于边的梯度（离得越远打折越多，容忍弯曲的书边）。
    func edgeTerm(_ p: CGPoint, _ q: CGPoint) -> Double {
        let length = hypot(Double(q.x - p.x), Double(q.y - p.y))
        guard length > 1 else { return 0 }
        let n = max(10, Int(length))
        let nx = -Double(q.y - p.y) / length, ny = Double(q.x - p.x) / length
        var total = 0.0
        gx.withUnsafeBufferPointer { gxp in
            gy.withUnsafeBufferPointer { gyp in
                for s in 0..<n {
                    let t = 0.04 + 0.92 * (Double(s) + 0.5) / Double(n)
                    let x0 = Double(p.x) + Double(q.x - p.x) * t, y0 = Double(p.y) + Double(q.y - p.y) * t
                    var best = 0.0
                    var o = -4.0
                    while o <= 4.001 {
                        let xi = min(w - 1, max(0, Int((x0 + nx * o).rounded())))
                        let yi = min(h - 1, max(0, Int((y0 + ny * o).rounded())))
                        let i = yi * w + xi
                        let g = abs(Double(gxp[i]) * nx + Double(gyp[i]) * ny)
                        best = max(best, min(g / 12, 1) * (1 - abs(o) / 9))
                        o += 0.75
                    }
                    total += best
                }
            }
        }
        return total / Double(n)
    }

    func isBorderSide(_ p: CGPoint, _ q: CGPoint) -> Bool {
        let ex = CGFloat(w - 1), ey = CGFloat(h - 1)
        if abs(p.x - q.x) < 1.5, (abs(p.x) < 1.5 || abs(p.x - ex) < 1.5) { return true }
        if abs(p.y - q.y) < 1.5, (abs(p.y) < 1.5 || abs(p.y - ey) < 1.5) { return true }
        return false
    }

    static func area(_ p: [CGPoint]) -> Double {
        var s: CGFloat = 0
        for i in 0..<4 { s += p[i].x * p[(i + 1) % 4].y - p[(i + 1) % 4].x * p[i].y }
        return Double(s / 2)
    }

    static func isConvex(_ p: [CGPoint]) -> Bool {
        for i in 0..<4 {
            let a = p[i], b = p[(i + 1) % 4], c = p[(i + 2) % 4]
            if (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x) <= 0 { return false }
        }
        return true
    }

    /// 与纸面主区域的重合度：精确率（四边形内是纸的比例）× 召回率（纸面被框进来的比例）的 F1。
    func regionF1(_ p: [CGPoint], grid: Int = 16) -> Double {
        var sum = 0.0
        paperSoft.withUnsafeBufferPointer { soft in
            for gyI in 0..<grid {
                let v = 0.02 + 0.96 * Double(gyI) / Double(grid - 1)
                let lx = Double(p[0].x) + Double(p[3].x - p[0].x) * v, ly = Double(p[0].y) + Double(p[3].y - p[0].y) * v
                let rx = Double(p[1].x) + Double(p[2].x - p[1].x) * v, ry = Double(p[1].y) + Double(p[2].y - p[1].y) * v
                for gxI in 0..<grid {
                    let u = 0.02 + 0.96 * Double(gxI) / Double(grid - 1)
                    let x = lx + (rx - lx) * u, y = ly + (ry - ly) * u
                    let xi = min(w - 1, max(0, Int(x.rounded()))), yi = min(h - 1, max(0, Int(y.rounded())))
                    sum += Double(soft[yi * w + xi])
                }
            }
        }
        let precision = sum / Double(grid * grid)
        let recall = min(1, precision * Self.area(p) / componentArea)
        return 2 * precision * recall / max(1e-6, precision + recall)
    }

    func score(_ p: [CGPoint], sides: [Double]) -> Double {
        let e = pow(sides.reduce(1) { $0 * (0.15 + 0.85 * $1) }, 0.25)
        return e * regionF1(p)
    }

    /// 任意四边形的得分（边界边按画面边处理）。
    func score(_ p: [CGPoint]) -> Double {
        let sides = (0..<4).map { k -> Double in
            let a = p[k], b = p[(k + 1) % 4]
            return isBorderSide(a, b) ? 0.45 : edgeTerm(a, b)
        }
        return score(p, sides: sides)
    }

    private func cachedSide(_ key: SideKey, _ line: PageLine, _ p: CGPoint, _ q: CGPoint) -> Double {
        if let v = sideCache[key] { return v }
        let v = line.isBorder ? 0.45 : edgeTerm(p, q)
        sideCache[key] = v
        return v
    }

    // MARK: 外框

    struct Candidate {
        var points: [CGPoint]
        var score: Double
        var borders: [Bool]   // 上、右、下、左
    }

    func bestOuter(foreground: Bool = false) -> Candidate? {
        var V = verticalLines, H = horizontalLines
        if foreground {
            let raw = rawContourGradients()
            func distinct(_ line: PageLine, from neighbors: [PageLine]) -> Bool {
                !neighbors.contains {
                    abs(line.rho - $0.rho) < 2 && abs(line.theta - $0.theta) < 3 * .pi / 180
                }
            }
            V += houghLines(vertical: true, outerGradient: raw).filter { distinct($0, from: V) }
            H += houghLines(vertical: false, outerGradient: raw).filter { distinct($0, from: H) }
            sideCache.removeAll(keepingCapacity: true)
        }
        let fw = Double(w), fh = Double(h)
        var best: Candidate?
        var bestForegroundRank = 0.0
        let vx = V.map { $0.x(atY: fh / 2) }, hy = H.map { $0.y(atX: fw / 2) }
        let center = CGPoint(x: fw / 2, y: fh / 2)
        let frameArea = fw * fh
        for li in V.indices {
            for ri in V.indices where vx[li] < vx[ri] {
                for ti in H.indices {
                    for bi in H.indices where hy[ti] < hy[bi] {
                        let l = V[li], r = V[ri], t = H[ti], b = H[bi]
                        guard let tl = Self.intersect(l, t), let tr = Self.intersect(r, t),
                              let br = Self.intersect(r, b), let bl = Self.intersect(l, b) else { continue }
                        let p = [tl, tr, br, bl]
                        let area = Self.area(p)
                        guard p.allSatisfy({ $0.x >= -2 && $0.x <= CGFloat(fw + 1) && $0.y >= -2 && $0.y <= CGFloat(fh + 1) }),
                              Self.isConvex(p), area >= 0.08 * frameArea else { continue }
                        let borders = [t.isBorder, r.isBorder, b.isBorder, l.isBorder]
                        if foreground {
                            guard area >= 0.20 * frameArea, Self.contains(center, in: p),
                                  borders.filter({ $0 }).count <= 2 else { continue }
                        }
                        let wt = Self.distance(tl, tr), wb = Self.distance(bl, br)
                        let hl = Self.distance(tl, bl), hr = Self.distance(tr, br)
                        let perspectiveLimit = foreground ? 1.45 : 2.0
                        guard min(wt, wb) >= 0.15 * fw, min(hl, hr) >= 0.15 * fh,
                              max(wt, wb) / min(wt, wb) <= perspectiveLimit,
                              max(hl, hr) / min(hl, hr) <= perspectiveLimit else { continue }
                        let keys = [SideKey(kind: 0, line: ti, a: li, b: ri), SideKey(kind: 1, line: ri, a: ti, b: bi),
                                    SideKey(kind: 2, line: bi, a: li, b: ri), SideKey(kind: 3, line: li, a: ti, b: bi)]
                        let lines = [t, r, b, l]
                        let sides = p.indices.map { cachedSide(keys[$0], lines[$0], p[$0], p[($0 + 1) % 4]) }
                        if foreground {
                            let visibleSides = sides.indices.filter { !borders[$0] }
                            let visible = visibleSides.map { sides[$0] }
                            guard let weakest = visible.min(), weakest >= 0.38 else { continue }
                            let mean = visible.reduce(0, +) / Double(visible.count)
                            let size = area / frameArea
                            let clipped = Double(4 - visible.count)
                            // 一个角出画时，两条相邻取景边来自同一次截断。
                            let cutsCorner = clipped == 2 && borders.indices.contains {
                                let next = ($0 + 1) % 4
                                return borders[$0] && borders[next]
                                    && foregroundReachesBorder(p[$0], p[next])
                                    && foregroundReachesBorder(p[next], p[(next + 1) % 4])
                            }
                            let clipPenalty = cutsCorner ? 0.135 : 0.115 * clipped
                            let confidence = 0.70 * mean + 0.15 * weakest + 0.15 * size - 0.035 * clipped
                            let completeOutline = clipped == 0 && size >= 0.58 && weakest >= 0.5
                            let geometryRank = 0.26 * mean + 0.07 * weakest + 0.50 * size - clipPenalty
                                + (completeOutline ? 0.12 : 0)
                            guard mean >= (visible.count == 4 ? 0.57 : 0.65), confidence >= 0.63,
                                  geometryRank + 0.27 > bestForegroundRank else { continue }
                            let appearances = visibleSides.map { index in
                                edgeAppearance(keys[index], p[index], p[(index + 1) % 4])
                            }
                            // 外框内侧应很快进入封面。键盘边与封面之间的大块亮桌面不能充当书边。
                            guard appearances.allSatisfy({ $0.foregroundFraction >= 0.40 }) else { continue }
                            let contrasts = appearances.map(\.contrast)
                            let meanContrast = contrasts.reduce(0, +) / Double(contrasts.count)
                            let weakestContrast = meanContrast >= 0 ? contrasts.min() ?? 0 : -(contrasts.max() ?? 0)
                            // 书的外轮廓通常是一致的明暗转换。封面大字的一侧常是反向转换。
                            let tones = appearances.map(\.insideTone)
                            let toneRange = (tones.max() ?? 0) - (tones.min() ?? 0)
                            let texture = appearances.map(\.insideVariation).reduce(0, +) / Double(appearances.count)
                            let coherentMargin = max(0, 1 - toneRange / 90 - texture / 36)
                            let rank = geometryRank + 0.07 * abs(meanContrast) + 0.05 * weakestContrast + 0.15 * coherentMargin
                            if rank > bestForegroundRank, paperCoverage(p) < 0.46 {
                                bestForegroundRank = rank
                                best = Candidate(points: p, score: confidence, borders: borders)
                            }
                            continue
                        }
                        // 边缘项是上界：已经比当前最好的差时不必再算重合度
                        let e = pow(sides.reduce(1) { $0 * (0.15 + 0.85 * $1) }, 0.25)
                        if let best, e <= best.score { continue }
                        let s = e * regionF1(p)
                        if best == nil || s > best!.score {
                            best = Candidate(points: p, score: s, borders: borders)
                        }
                    }
                }
            }
        }
        return best
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(Double(a.x - b.x), Double(a.y - b.y)) }

    private struct EdgeAppearance {
        var contrast: Double
        var insideTone: Double
        var insideVariation: Double
        var foregroundFraction: Double
    }

    private func edgeAppearance(_ key: SideKey, _ p: CGPoint, _ q: CGPoint) -> EdgeAppearance {
        if let cached = appearanceCache[key] { return cached }
        let length = Self.distance(p, q)
        let nx = (p.y - q.y) / length, ny = (q.x - p.x) / length
        var total = 0.0
        var foreground = 0
        var interior: [Float] = []
        for index in 0..<24 {
            let pt = Self.lerp(p, q, (Double(index) + 1) / 25)
            let inside = sample(luma, pt.x + 4 * nx, pt.y + 4 * ny)
            let outside = sample(luma, pt.x - 4 * nx, pt.y - 4 * ny)
            interior.append(inside)
            if sample(paperness, pt.x + 4 * nx, pt.y + 4 * ny) < 0.58 { foreground += 1 }
            total += min(1, max(-1, Double(outside - inside) / 32))
        }
        let tone = Self.percentile(interior, 0.5)
        let result = EdgeAppearance(contrast: total / 24, insideTone: Double(tone),
                                    insideVariation: Double(Self.percentile(interior.map { abs($0 - tone) }, 0.5)),
                                    foregroundFraction: Double(foreground) / 24)
        appearanceCache[key] = result
        return result
    }

    private func foregroundReachesBorder(_ p: CGPoint, _ q: CGPoint) -> Bool {
        let length = Self.distance(p, q)
        let nx = (p.y - q.y) / length, ny = (q.x - p.x) / length
        let hits = (1...12).filter { index in
            let point = Self.lerp(p, q, Double(index) / 13)
            return sample(paperness, point.x + 3 * nx, point.y + 3 * ny) < 0.45
        }.count
        return hits >= 9
    }

    static func contains(_ point: CGPoint, in quad: [CGPoint]) -> Bool {
        quad.indices.allSatisfy { index in
            let a = quad[index], b = quad[(index + 1) % 4]
            return (b.x - a.x) * (point.y - a.y) >= (b.y - a.y) * (point.x - a.x)
        }
    }

    func paperCoverage(_ quad: [CGPoint]) -> Double {
        var hits = 0
        for row in 1...7 {
            let v = Double(row) / 8
            let left = Self.lerp(quad[0], quad[3], v)
            let right = Self.lerp(quad[1], quad[2], v)
            for col in 1...7 {
                let p = Self.lerp(left, right, Double(col) / 8)
                if sample(paperness, p.x, p.y) >= 0.55, sample(closedLuma, p.x, p.y) >= 100 { hits += 1 }
            }
        }
        return Double(hits) / 49
    }

    static func lerp(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    // MARK: 贴边

    /// 每条可动的边沿法线找纸面边界；角点 = 相邻两条边靠近这个角的一段的切线交点。
    func refine(_ quad: [CGPoint], fixed: [Bool]) -> [CGPoint] {
        typealias Line = (point: CGPoint, direction: CGVector)
        var ends: [(Line?, Line?)?] = []
        for k in 0..<4 {
            let p = quad[k], q = quad[(k + 1) % 4]
            guard !fixed[k] else { ends.append(nil); continue }
            let length = Self.distance(p, q)
            guard length > 4 else { ends.append(nil); continue }
            let nx = -Double(q.y - p.y) / length, ny = Double(q.x - p.x) / length
            let n = 30
            var found: [(t: Double, x: Double, y: Double)] = []
            for s in 0..<n {
                let t = 0.03 + 0.94 * (Double(s) + 0.5) / Double(n)
                let x0 = Double(p.x) + Double(q.x - p.x) * t, y0 = Double(p.y) + Double(q.y - p.y) * t
                var best = -1.0, bx = x0, by = y0
                var o = -8.0
                while o <= 8.001 {
                    let xi = x0 + nx * o, yi = y0 + ny * o
                    var inside = 0.0, outside = 0.0
                    for d in 1...3 {
                        inside += Double(sample(softPaperAll, xi + nx * Double(d), yi + ny * Double(d)))
                        outside += Double(sample(softPaperAll, xi - nx * Double(d), yi - ny * Double(d)))
                    }
                    let v = (inside - outside) / 3 - abs(o) * 0.01
                    if v > best { best = v; bx = xi; by = yi }
                    o += 0.5
                }
                if best > 0.35 { found.append((t, bx, by)) }
            }
            guard Double(found.count) >= Double(n) * 0.4 else { ends.append(nil); continue }
            let first = found.filter { $0.t < 0.4 }, last = found.filter { $0.t > 0.6 }
            ends.append((Self.fitLine(first), Self.fitLine(last)))
        }
        let maxShift = 0.08 * hypot(Double(w), Double(h))
        return (0..<4).map { c in
            let a = ends[(c + 3) % 4], b = ends[c]
            let ta = a?.1, tb = b?.0
            let original = quad[c]
            guard ta != nil || tb != nil else { return original }
            func sideLine(_ k: Int) -> Line {
                let p = quad[k], q = quad[(k + 1) % 4]
                return (p, CGVector(dx: q.x - p.x, dy: q.y - p.y))
            }
            let la = ta ?? sideLine((c + 3) % 4), lb = tb ?? sideLine(c)
            guard let pt = Self.intersect(la, lb), Self.distance(pt, original) <= maxShift else { return original }
            return CGPoint(x: min(max(pt.x, 0), CGFloat(w - 1)), y: min(max(pt.y, 0), CGFloat(h - 1)))
        }
    }

    static func fitLine(_ pts: [(t: Double, x: Double, y: Double)]) -> (point: CGPoint, direction: CGVector)? {
        guard pts.count >= 4 else { return nil }
        let mx = pts.map(\.x).reduce(0, +) / Double(pts.count), my = pts.map(\.y).reduce(0, +) / Double(pts.count)
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for p in pts {
            sxx += (p.x - mx) * (p.x - mx); syy += (p.y - my) * (p.y - my); sxy += (p.x - mx) * (p.y - my)
        }
        // 主方向（协方差矩阵最大特征向量）
        let angle = 0.5 * atan2(2 * sxy, sxx - syy)
        return (CGPoint(x: mx, y: my), CGVector(dx: cos(angle), dy: sin(angle)))
    }

    static func intersect(_ a: (point: CGPoint, direction: CGVector), _ b: (point: CGPoint, direction: CGVector)) -> CGPoint? {
        let (x1, y1, dx1, dy1) = (Double(a.point.x), Double(a.point.y), Double(a.direction.dx), Double(a.direction.dy))
        let (x2, y2, dx2, dy2) = (Double(b.point.x), Double(b.point.y), Double(b.direction.dx), Double(b.direction.dy))
        let det = dx1 * -dy2 - dy1 * -dx2
        guard abs(det) > 1e-9 else { return nil }
        let t = ((x2 - x1) * -dy2 - (y2 - y1) * -dx2) / det
        return CGPoint(x: x1 + dx1 * t, y: y1 + dy1 * t)
    }

    // MARK: 中缝

    struct GutterResult {
        var top: CGPoint
        var bottom: CGPoint
        var confidence: Double
        var score: Double
        var endCoverage: Double
    }

    func findGutter(in quad: [CGPoint], borders: [Bool]) -> GutterResult? {
        let wq = (Self.distance(quad[0], quad[1]) + Self.distance(quad[3], quad[2])) / 2
        let hq = (Self.distance(quad[0], quad[3]) + Self.distance(quad[1], quad[2])) / 2
        guard wq > 8, hq > 8 else { return nil }
        let rw = 160
        let rh = Int(max(60, min(320, (Double(rw) * hq / wq).rounded())))
        guard let homography = Homography(from: [CGPoint(x: 0, y: 0), CGPoint(x: rw - 1, y: 0),
                                                 CGPoint(x: rw - 1, y: rh - 1), CGPoint(x: 0, y: rh - 1)],
                                          to: quad) else { return nil }
        let n = rw * rh
        var L = [Float](repeating: 0, count: n), Lc = L
        for y in 0..<rh {
            for x in 0..<rw {
                let p = homography.apply(CGPoint(x: x, y: y))
                L[y * rw + x] = sample(luma, Double(p.x), Double(p.y))
                Lc[y * rw + x] = sample(closedLuma, Double(p.x), Double(p.y))
            }
        }
        let Lv = Self.boxFilter(L, w: rw, h: rh, radius: 2, horizontal: false)
        let Lcv = Self.boxFilter(Lc, w: rw, h: rh, radius: 3, horizontal: false)
        let reference = Self.percentile(Lc, 0.9)
        var valley = [Float](repeating: 0, count: n), step = valley, textRaw = valley
        for y in 0..<rh {
            for x in 0..<rw {
                let i = y * rw + x
                var v: Float = 0
                for d in [2, 4, 7] {
                    let l = Lv[y * rw + max(0, x - d)], r = Lv[y * rw + min(rw - 1, x + d)]
                    v = max(v, min(l, r) - Lv[i])
                }
                valley[i] = max(0, v)
                var lm: Float = 0, rm: Float = 0
                for j in -2...2 {
                    lm += Lcv[y * rw + min(rw - 1, max(0, x - 5 + j))]
                    rm += Lcv[y * rw + min(rw - 1, max(0, x + 5 + j))]
                }
                step[i] = (rm - lm) / 5
                let up = L[max(0, y - 1) * rw + x], down = L[min(rh - 1, y + 1) * rw + x]
                textRaw[i] = abs(down - up) > 18 ? 1 : 0
            }
        }
        let text = Self.boxFilter(textRaw, w: rw, h: rh, radius: 1, horizontal: true)
        let vt = max(3, 0.025 * reference), st = max(5, 0.04 * reference)
        let rows = Array(Int(0.03 * Double(rh))..<Int(0.97 * Double(rh)))
        let k = max(3, Int(0.12 * Double(rh)))
        var lo = borders[3] ? 0.05 : 0.12, hi = borders[1] ? 0.95 : 0.88
        lo = max(lo, 10 / Double(rw)); hi = min(hi, 1 - 10 / Double(rw))
        var sideText: Float = 0
        do {
            var s: Float = 0, c = 0
            for y in rows { for x in Int(0.1 * Double(rw))..<Int(0.9 * Double(rw)) { s += text[y * rw + x]; c += 1 } }
            sideText = c > 0 ? s / Float(c) : 0
        }
        let maxDx = Int(0.06 * Double(rw))
        // 上下页边处（最外 1%–7% 的行）：真的中缝一直通到页边，正文里的竖线、栏线通常到不了
        let endRows = Array(Int(0.01 * Double(rh))..<max(Int(0.01 * Double(rh)) + 1, Int(0.07 * Double(rh))))
            + Array(Int(0.93 * Double(rh))..<max(Int(0.93 * Double(rh)) + 1, Int(0.99 * Double(rh))))
        let endHalf = endRows.count / 2
        var results: [(score: Double, xt: Int, xb: Int, raw: Double, end: Double)] = []
        var r = [Float](repeating: 0, count: rows.count), s = r
        let lowX = Int(lo * Double(rw)), highX = Int(hi * Double(rw))
        guard highX > lowX else { return nil }
        func signal(_ y: Int, _ xt: Int, _ xb: Int, _ sign: Float) -> (normalized: Float, raw: Float) {
            let x = Int((Double(xt) + Double(xb - xt) * Double(y) / Double(rh - 1)).rounded())
            let i = y * rw + x
            let v = max(valley[i], valley[i - 1], valley[i + 1])
            let st_ = max(0, sign * step[i])
            return (max(v / vt, st_ / st), max(v, 0.8 * st_))
        }
        for xt in lowX..<highX {
            for dx in -maxDx...maxDx {
                let xb = xt + dx
                guard Double(xb) >= lo * Double(rw), Double(xb) < hi * Double(rw) else { continue }
                var textSum: Float = 0
                var negativeSteps = 0
                for (j, y) in rows.enumerated() {
                    let x = Int((Double(xt) + Double(xb - xt) * Double(y) / Double(rh - 1)).rounded())
                    let i = y * rw + x
                    r[j] = max(valley[i], valley[i - 1], valley[i + 1]) / vt
                    s[j] = step[i]
                    if s[j] < 0 { negativeSteps += 1 }
                    textSum += text[i]
                }
                // 这里只用阶跃中位数的符号，数负值即可。
                let sign: Float = negativeSteps > s.count / 2 ? -1 : 1
                var covered = 0, strength: Float = 0, topHit = 0, bottomHit = 0, raw: Float = 0
                for j in rows.indices {
                    let stepValue = max(0, sign * s[j])
                    let value = min(max(r[j], stepValue / st), 2)
                    raw += max(r[j] * vt, 0.8 * stepValue)
                    if value >= 1 { covered += 1 }
                    strength += value
                    if j < k, value >= 0.7 { topHit += 1 }
                    if j >= rows.count - k, value >= 0.7 { bottomHit += 1 }
                }
                var endTop = 0, endBottom = 0
                for (j, y) in endRows.enumerated() where signal(y, xt, xb, sign).normalized >= 0.6 {
                    if j < endHalf { endTop += 1 } else { endBottom += 1 }
                }
                let count = Double(rows.count)
                let coverage = Double(covered) / count
                let marginCoverage = min(Double(topHit), Double(bottomHit)) / Double(k)
                let endCoverage = min(Double(endTop) / Double(max(1, endHalf)), Double(endBottom) / Double(max(1, endRows.count - endHalf)))
                let meanStrength = Double(strength) / count / 2
                let textPenalty = min(1, max(0, Double(textSum) / count / max(Double(sideText), 0.03) - 0.4))
                let score = (0.4 * coverage + 0.15 * meanStrength + 0.25 * marginCoverage + 0.2 * endCoverage) * (1 - 0.7 * textPenalty)
                results.append((score, xt, xb, Double(raw) / count, endCoverage))
            }
        }
        guard var top = results.max(by: { $0.score < $1.score }) else { return nil }
        // 宽阴影谷里很多位置都满分：在这一簇里取信号最强（谷底 / 台阶最陡）的那条
        let center = Double(top.xt + top.xb) / 2
        if let deepest = results.filter({ abs(Double($0.xt + $0.xb) / 2 - center) <= 0.08 * Double(rw) && $0.score >= top.score - 0.05 })
            .max(by: { $0.raw < $1.raw }) { top = deepest }
        let topCenter = Double(top.xt + top.xb) / 2
        let second = results.filter { abs(Double($0.xt + $0.xb) / 2 - topCenter) > 0.15 * Double(rw) }
            .max(by: { $0.score < $1.score })?.score ?? 0
        // 到不了上下页边的竖线（栏线、插画里的绳子）不算中缝
        let confidence = min(1, max(0, (top.score - 0.35) / 0.3)) * min(1, max(0, (top.score - second) / 0.12))
            * min(1, top.end / 0.5)
        return GutterResult(top: homography.apply(CGPoint(x: top.xt, y: 0)),
                            bottom: homography.apply(CGPoint(x: top.xb, y: rh - 1)),
                            confidence: confidence, score: top.score, endCoverage: top.end)
    }

    // MARK: 接页（双页模式，另一页不像纸）

    func extendSpread(_ outer: [CGPoint], borders: [Bool]) -> (score: Double, quad: [CGPoint], gutter: (CGPoint, CGPoint), left: Bool)? {
        typealias Line = (point: CGPoint, direction: CGVector)
        func line(_ l: PageLine) -> Line { (l.point, l.direction) }
        var best: (score: Double, quad: [CGPoint], gutter: (CGPoint, CGPoint), left: Bool)?
        let pageWidth = (Self.distance(outer[0], outer[1]) + Self.distance(outer[3], outer[2])) / 2
        let fw = CGFloat(w), fh = CGFloat(h)
        for left in [true, false] {
            guard !borders[left ? 3 : 1] else { continue }
            let a = left ? outer[0] : outer[1], b = left ? outer[3] : outer[2]
            let shared: Line = (a, CGVector(dx: b.x - a.x, dy: b.y - a.y))
            let sharedMidX = Double(a.x + b.x) / 2
            for l in verticalLines {
                let xm = l.x(atY: Double(h) / 2)
                let distance = left ? sharedMidX - xm : xm - sharedMidX
                guard distance >= 0.3 * pageWidth, distance <= 1.6 * pageWidth else { continue }
                for t in horizontalLines {
                    for bb in horizontalLines where !(t.theta == bb.theta && t.rho == bb.rho) {
                        guard let p1 = Self.intersect(line(l), line(t)), let p2 = Self.intersect(shared, line(t)),
                              let p3 = Self.intersect(shared, line(bb)), let p4 = Self.intersect(line(l), line(bb)) else { continue }
                        let quad = left ? [p1, p2, p3, p4] : [p2, p1, p4, p3]
                        guard quad.allSatisfy({ $0.x >= -2 && $0.x <= fw + 1 && $0.y >= -2 && $0.y <= fh + 1 }),
                              Self.isConvex(quad),
                              Self.distance(p2, a) <= 0.08 * Double(h), Self.distance(p3, b) <= 0.08 * Double(h) else { continue }
                        var sides: [Double] = []
                        for k in 0..<4 {
                            if (left && k == 1) || (!left && k == 3) { continue }
                            let isBorder = (l.isBorder && (k == 1 || k == 3)) || (t.isBorder && k == 0) || (bb.isBorder && k == 2)
                            sides.append(isBorder ? 0.45 : edgeTerm(quad[k], quad[(k + 1) % 4]))
                        }
                        let e = pow(sides.reduce(1) { $0 * (0.15 + 0.85 * $1) }, 1.0 / 3)
                        if best == nil || e > best!.score { best = (e, quad, (p2, p3), left) }
                    }
                }
            }
        }
        return best
    }

    // MARK: 折边（页面在这条边外继续，例如另一页只露出一条）

    /// 竖直边外侧仍是纸：这条边是中缝 / 折痕，不是纸张边缘。返回外侧是纸的采样比例。
    func foldScore(_ p: CGPoint, _ q: CGPoint) -> Double {
        let length = Self.distance(p, q)
        guard length > 4 else { return 0 }
        let nx = -Double(q.y - p.y) / length, ny = Double(q.x - p.x) / length   // 指向页内
        var hits = 0
        let n = 20
        for s in 0..<n {
            let t = 0.1 + 0.8 * (Double(s) + 0.5) / Double(n)
            let x0 = Double(p.x) + Double(q.x - p.x) * t, y0 = Double(p.y) + Double(q.y - p.y) * t
            var inside = 0.0, outside = 0.0, count = 0.0
            for d in stride(from: 2.0, through: 5.0, by: 1.0) {
                let ox = x0 - nx * d, oy = y0 - ny * d
                guard ox >= 0, ox <= Double(w - 1), oy >= 0, oy <= Double(h - 1) else { continue }
                outside += Double(sample(softPaperAll, ox, oy))
                inside += Double(sample(softPaperAll, x0 + nx * d, y0 + ny * d))
                count += 1
            }
            if count >= 2, outside / count > 0.6, inside / count > 0.6 { hits += 1 }
        }
        return Double(hits) / Double(n)
    }

    // MARK: 汇总

    func run(gutterThreshold: Double, foundThreshold: Double, mode: ScanCaptureMode?) -> BookPageDetector.Analysis {
        var analysis = BookPageDetector.Analysis(width: w, height: h, outer: nil, outerScore: 0, outerBorders: [false, false, false, false],
                                                 gutter: nil, gutterConfidence: 0, single: nil, singleGutter: nil,
                                                 spread: nil, spreadGutter: nil, spreadGutterConfidence: 0)
        let paper = bestOuter()
        let middle = (h / 2 - h / 12)...(h / 2 + h / 12)
        let centralPaper = middle.reduce(0) { hits, y in
            hits + [w / 3, w / 2, 2 * w / 3].filter { paperness[y * w + $0] >= 0.55 }.count
        }
        let centerIsPaper = centralPaper * 2 >= middle.count * 3
        let center = CGPoint(x: w / 2, y: h / 2)
        let hasCentralPaper = paper.map {
            $0.score >= foundThreshold && Self.contains(center, in: $0.points)
        } ?? false
        if !hasCentralPaper,
           let foreground = bestOuter(foreground: true),
           foreground.score >= max(0.63, foundThreshold),
           !centerIsPaper || foreground.score >= (paper?.score ?? 0) + 0.08 {
            analysis.outer = foreground.points
            analysis.outerScore = foreground.score
            analysis.outerBorders = foreground.borders
            analysis.single = foreground.points
            analysis.spread = foreground.points
            if !hasSharpDetail(foreground.points, borders: foreground.borders) {
                analysis.outerScore = min(analysis.outerScore, foundThreshold.nextDown)
            }
            return analysis
        }
        guard let candidate = paper else { return analysis }
        let outer = refine(candidate.points, fixed: candidate.borders)
        analysis.outer = outer
        analysis.outerScore = candidate.score
        analysis.outerBorders = candidate.borders
        analysis.single = outer
        analysis.spread = outer
        if !centerIsPaper, !Self.contains(center, in: outer) {
            // 深色主体还没框住时，角落里的白色矩形只能作为手动参考。
            analysis.outerScore = min(analysis.outerScore, foundThreshold.nextDown)
            return analysis
        }
        // 纸面重合度太低时，强阶跃也可能只是桌面与封面的交界。
        guard paperCoverage(outer) >= 0.56, candidate.score >= min(foundThreshold, 0.40) else { return analysis }
        if !hasSharpDetail(candidate.points, borders: candidate.borders) {
            analysis.outerScore = min(analysis.outerScore, foundThreshold.nextDown)
            return analysis
        }
        let width = Self.distance(outer[0], outer[1]) + Self.distance(outer[3], outer[2])
        let height = Self.distance(outer[0], outer[3]) + Self.distance(outer[1], outer[2])
        let canContainSpread = width >= 0.8 * height || candidate.borders.contains(true)
        let gutter = mode != .singlePage || canContainSpread ? findGutter(in: outer, borders: candidate.borders) : nil
        if let gutter {
            analysis.gutter = (gutter.top, gutter.bottom)
            analysis.gutterConfidence = gutter.confidence
        }
        if let gutter, gutter.confidence >= gutterThreshold {
            analysis.spreadGutter = (gutter.top, gutter.bottom)
            analysis.spreadGutterConfidence = gutter.confidence
            let left = [outer[0], gutter.top, gutter.bottom, outer[3]]
            let right = [gutter.top, outer[1], outer[2], gutter.bottom]
            if mode != .bookSpread,
               gutter.confidence >= max(gutterThreshold, 0.45), gutter.endCoverage >= 0.5,
               Self.isConvex(left), Self.isConvex(right) {
                let leftPaper = paperCoverage(left), rightPaper = paperCoverage(right)
                let twoBrightPages = min(leftPaper, rightPaper) >= 0.60
                // 全出血插画的邻页需要更强的装订线和另一条可见页边。
                let illustratedSpread = max(leftPaper, rightPaper) >= 0.78 && candidate.score >= foundThreshold
                    && gutter.confidence >= 0.80 && gutter.endCoverage >= 0.65
                    && (leftPaper < rightPaper
                        ? !candidate.borders[3] && edgeTerm(outer[3], outer[0]) >= 0.45
                        : !candidate.borders[1] && edgeTerm(outer[1], outer[2]) >= 0.45)
                guard twoBrightPages || illustratedSpread else { return analysis }
                let leftScore = score(left) * Self.area(left).squareRoot()
                let rightScore = score(right) * Self.area(right).squareRoot()
                let chooseLeft = twoBrightPages ? leftScore >= rightScore : leftPaper > rightPaper
                let page = chooseLeft ? left : right
                let confidence = twoBrightPages
                    ? singlePageConfidence(page, base: candidate.score, hasClippedSide: candidate.borders.contains(true))
                    : candidate.score
                if confidence >= foundThreshold {
                    analysis.single = page
                    analysis.singleGutter = (gutter.top, gutter.bottom)
                    analysis.singleScore = confidence
                }
            }
        } else if let extension_ = extendSpread(outer, borders: candidate.borders), extension_.score >= 0.6 {
            let q = extension_.quad
            analysis.spread = extension_.left ? [q[0], outer[1], outer[2], q[3]] : [outer[0], q[1], q[2], outer[3]]
            analysis.spreadGutter = extension_.gutter
            analysis.spreadGutterConfidence = min(1, (extension_.score - 0.5) / 0.3)
            if mode != .bookSpread, extension_.score >= 0.72, paperCoverage(q) >= 0.60 {
                analysis.singleScore = singlePageConfidence(outer, base: candidate.score,
                                                            hasClippedSide: candidate.borders.contains(true))
            }
            // 已经框出一页时保留书页标记供审片压平。接出的插画页不参与单页裁切。
            if (analysis.singleScore ?? candidate.score) >= foundThreshold {
                analysis.singleGutter = extension_.gutter
                analysis.gutterConfidence = analysis.spreadGutterConfidence
            }
        } else {
            // 另一页只露出一条（或被手挡住）：外侧仍是纸的左 / 右边当作中缝；双页外框延伸到画面边
            for right in [true, false] {
                let k = right ? 1 : 3
                guard !candidate.borders[k] else { continue }
                let a = outer[k], b = outer[(k + 1) % 4]
                let fold = foldScore(a, b)
                guard fold >= 0.7 else { continue }
                let line = right ? (top: a, bottom: b) : (top: b, bottom: a)
                if mode != .bookSpread, fold >= 0.85 {
                    analysis.singleScore = singlePageConfidence(outer, base: candidate.score,
                                                                hasClippedSide: candidate.borders.contains(true))
                }
                if (analysis.singleScore ?? candidate.score) >= foundThreshold {
                    analysis.singleGutter = line
                    analysis.gutterConfidence = fold
                }
                analysis.spreadGutter = line
                analysis.spreadGutterConfidence = fold
                let border = right ? PageLine(theta: 0, rho: Double(w - 1), isBorder: true) : PageLine(theta: 0, rho: 0, isBorder: true)
                let topLine = (point: outer[0], direction: CGVector(dx: outer[1].x - outer[0].x, dy: outer[1].y - outer[0].y))
                let bottomLine = (point: outer[3], direction: CGVector(dx: outer[2].x - outer[3].x, dy: outer[2].y - outer[3].y))
                let borderLine = (point: border.point, direction: border.direction)
                if let t = Self.intersect(topLine, borderLine), let bt = Self.intersect(bottomLine, borderLine),
                   t.y >= -0.08 * CGFloat(h), bt.y <= 1.08 * CGFloat(h), t.y < bt.y {
                    let maxY = CGFloat(h - 1)
                    let clampY = { (p: CGPoint) in CGPoint(x: p.x, y: min(max(p.y, 0), maxY)) }
                    let extended = right ? [outer[0], clampY(t), clampY(bt), outer[3]] : [clampY(t), outer[1], outer[2], clampY(bt)]
                    if Self.isConvex(extended) { analysis.spread = extended }
                }
                break
            }
        }
        return analysis
    }

    /// 取景裁掉邻页时，外框 F1 会受剩余纸面和人工边界拖低。
    /// 只对已经确认切分的亮纸页，用可见页内的清晰文字补足这一项。
    func singlePageConfidence(_ page: [CGPoint], base: Double, hasClippedSide: Bool) -> Double {
        guard base < 0.60, hasClippedSide, paperCoverage(page) >= 0.78 else { return base }
        var transitions = 0
        for row in 2...22 {
            let v = Double(row) / 24
            let left = Self.lerp(page[0], page[3], v), right = Self.lerp(page[1], page[2], v)
            for col in 2...22 {
                let p = Self.lerp(left, right, Double(col) / 24)
                if abs(sample(luma, p.x, p.y - 1) - sample(luma, p.x, p.y + 1)) >= 20 { transitions += 1 }
            }
        }
        return transitions >= 36 ? 0.63 : base
    }

    /// 宽而模糊的轮廓也能在 Hough 累积图里投很多票。检查原始分析图里的窄边缘或正文笔画。
    func hasSharpDetail(_ quad: [CGPoint], borders: [Bool]) -> Bool {
        func sharp(_ x: Int, _ y: Int, threshold: Float) -> Bool {
            guard x > 0, y > 0, x < w - 1, y < h - 1 else { return false }
            let i = y * w + x
            return rgb.contains { channel in
                let center = 2 * channel[i]
                return abs(channel[i - 1] + channel[i + 1] - center) >= threshold
                    || abs(channel[i - w] + channel[i + w] - center) >= threshold
            }
        }
        var sharpSides = 0
        for side in quad.indices where !borders[side] {
            let p = quad[side], q = quad[(side + 1) % 4]
            let length = Self.distance(p, q)
            let nx = (p.y - q.y) / length, ny = (q.x - p.x) / length
            let hits = (1...20).filter { index in
                let pt = Self.lerp(p, q, Double(index) / 21)
                return (-4...4).contains { offset in
                    sharp(Int((pt.x + nx * Double(offset)).rounded()), Int((pt.y + ny * Double(offset)).rounded()), threshold: 12)
                }
            }.count
            if hits >= 8 { sharpSides += 1 }
        }
        if sharpSides >= 2 { return true }
        var hits = 0
        for row in 2...22 {
            let left = Self.lerp(quad[0], quad[3], Double(row) / 24)
            let right = Self.lerp(quad[1], quad[2], Double(row) / 24)
            for col in 2...22 {
                let p = Self.lerp(left, right, Double(col) / 24)
                if sharp(Int(p.x.rounded()), Int(p.y.rounded()), threshold: 16) { hits += 1 }
            }
        }
        return hits >= 24
    }
}

// MARK: - 透视

/// 平面单应：把一个四边形映射到另一个。
struct Homography {
    private var m: [Double]

    init?(from src: [CGPoint], to dst: [CGPoint]) {
        guard src.count == 4, dst.count == 4 else { return nil }
        var a = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for i in 0..<4 {
            let (x, y, u, v) = (Double(src[i].x), Double(src[i].y), Double(dst[i].x), Double(dst[i].y))
            a[2 * i] = [x, y, 1, 0, 0, 0, -u * x, -u * y, u]
            a[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y, v]
        }
        // 高斯消元（部分主元）
        for col in 0..<8 {
            guard let pivot = (col..<8).max(by: { abs(a[$0][col]) < abs(a[$1][col]) }), abs(a[pivot][col]) > 1e-12 else { return nil }
            a.swapAt(col, pivot)
            for row in 0..<8 where row != col {
                let f = a[row][col] / a[col][col]
                if f == 0 { continue }
                for c in col..<9 { a[row][c] -= f * a[col][c] }
            }
        }
        m = (0..<8).map { a[$0][8] / a[$0][$0] } + [1]
    }

    func apply(_ p: CGPoint) -> CGPoint {
        let x = Double(p.x), y = Double(p.y)
        let d = m[6] * x + m[7] * y + m[8]
        return CGPoint(x: (m[0] * x + m[1] * y + m[2]) / d, y: (m[3] * x + m[4] * y + m[5]) / d)
    }
}
