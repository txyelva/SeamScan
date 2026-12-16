import Accelerate
import CoreGraphics
import Foundation

/// 整页修整的分析层（分析图，长边约 1200 px）：纸色、纸面区域、背景边、手指、墨迹。
/// 所有阈值都相对这张纸本身的颜色和亮度，提白前的彩色页、提白后的扫描件都适用。
struct PageFeatures {
    let width: Int
    let height: Int
    let raster: PageRaster
    /// 亮度 0...255
    let lum: [Float]
    /// 附近的纸有多亮（大半径最大值滤波），判断墨迹和阴影用
    let localPaper: [Float]
    let paper: (r: Float, g: Float, b: Float)
    let paperLum: Float
    /// 像纸：够亮、色度和纸接近（阴影里的纸保留色度）
    var paperish: [Bool]
    /// 像背景：色度明显不是纸（蓝床单、木桌、皮肤）或者很黑（书脊、暗角）
    var backgroundLike: [Bool]
    /// 肤色、并且不是纸色
    var skin: [Bool]
    /// 墨迹：比附近的纸暗 30% 以上
    var ink: [Bool]
    /// 取样落在原图里（旋正后四角会有原图之外的空白）
    var valid: [Bool]

    init?(_ raster: PageRaster, valid: [UInt8]? = nil) {
        let w = raster.width, h = raster.height
        guard w >= 32, h >= 32 else { return nil }
        width = w
        height = h
        self.raster = raster
        let count = w * h
        var lum = [Float](repeating: 0, count: count)
        raster.pixels.withUnsafeBufferPointer { p in
            for i in 0..<count {
                lum[i] = 0.299 * Float(p[i * 4]) + 0.587 * Float(p[i * 4 + 1]) + 0.114 * Float(p[i * 4 + 2])
            }
        }
        self.lum = lum
        let validMask: [Bool]
        if let valid { validMask = valid.map { $0 != 0 } } else { validMask = [Bool](repeating: true, count: count) }
        self.valid = validMask

        // 纸色：中间 60% 区域里最亮的四分之一、颜色不太鲜艳的像素
        var samples: [(Float, Int)] = []
        let step = max(1, min(w, h) / 160)
        for y in Swift.stride(from: h / 5, to: h - h / 5, by: step) {
            for x in Swift.stride(from: w / 5, to: w - w / 5, by: step) where validMask[y * w + x] {
                let i = y * w + x
                let r = raster.pixels[i * 4], g = raster.pixels[i * 4 + 1], b = raster.pixels[i * 4 + 2]
                guard Int(max(r, g, b)) - Int(min(r, g, b)) <= 60 else { continue }
                samples.append((lum[i], i))
            }
        }
        guard samples.count >= 50 else { return nil }
        samples.sort { $0.0 < $1.0 }
        let top = samples[(samples.count * 3 / 4)...]
        var pr: Float = 0, pg: Float = 0, pb: Float = 0
        for (_, i) in top {
            pr += Float(raster.pixels[i * 4]); pg += Float(raster.pixels[i * 4 + 1]); pb += Float(raster.pixels[i * 4 + 2])
        }
        let n = Float(top.count)
        paper = (pr / n, pg / n, pb / n)
        paperLum = max(40, 0.299 * paper.r + 0.587 * paper.g + 0.114 * paper.b)

        let localPaper = Self.maxFilter(lum, width: w, height: h, radius: max(4, max(w, h) / 50))
        self.localPaper = localPaper
        let paper = self.paper, paperLum = self.paperLum

        var paperish = [Bool](repeating: false, count: count)
        var backgroundLike = [Bool](repeating: false, count: count)
        var skin = [Bool](repeating: false, count: count)
        var ink = [Bool](repeating: false, count: count)
        let paperChroma = (paper.r / paperLum, paper.g / paperLum, paper.b / paperLum)
        raster.pixels.withUnsafeBufferPointer { p in
            for i in 0..<count {
                let r = Float(p[i * 4]), g = Float(p[i * 4 + 1]), b = Float(p[i * 4 + 2])
                let l = max(8, lum[i])
                let chroma = max(abs(r / l - paperChroma.0), abs(g / l - paperChroma.1), abs(b / l - paperChroma.2))
                guard validMask[i] else { backgroundLike[i] = true; continue }
                paperish[i] = lum[i] >= 0.5 * paperLum && chroma <= 0.12
                backgroundLike[i] = (chroma > 0.15 && lum[i] > 0.12 * paperLum) || lum[i] < 0.3 * paperLum
                skin[i] = chroma > 0.08 && lum[i] > 0.3 * paperLum && Self.isSkinTone(r: r, g: g, b: b)
                ink[i] = localPaper[i] > 60 && lum[i] < localPaper[i] * 0.7
            }
        }
        self.paperish = paperish
        self.backgroundLike = backgroundLike
        self.skin = skin
        self.ink = ink
    }

    /// 与 `EdgeCleanup` 相同的 YCbCr 肤色范围
    @inline(__always)
    static func isSkinTone(r: Float, g: Float, b: Float) -> Bool {
        let cb = 128 + (-43 * r - 85 * g + 128 * b) / 256
        let cr = 128 + (128 * r - 107 * g - 21 * b) / 256
        return r >= 105 && r - g >= 12 && g > b && (77...127).contains(cb) && (133...173).contains(cr)
    }

    @inline(__always) func index(_ x: Int, _ y: Int) -> Int { y * width + x }

    /// 和纸色的色度差（各通道 值/亮度 与纸的差，取最大）
    @inline(__always) func chroma(_ i: Int) -> Float {
        let l = max(8, lum[i])
        return max(abs(Float(raster.pixels[i * 4]) / l - paper.r / paperLum),
                   abs(Float(raster.pixels[i * 4 + 1]) / l - paper.g / paperLum),
                   abs(Float(raster.pixels[i * 4 + 2]) / l - paper.b / paperLum))
    }

    // MARK: - 形态学（vImage，二值 = 0 / 255）

    static func maxFilter(_ values: [Float], width w: Int, height h: Int, radius: Int) -> [Float] {
        var bytes = values.map { UInt8(min(255, max(0, $0))) }
        var out = [UInt8](repeating: 0, count: w * h)
        let kernel = vImagePixelCount(radius * 2 + 1)
        bytes.withUnsafeMutableBytes { s in
            out.withUnsafeMutableBytes { d in
                var src = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                var dst = vImage_Buffer(data: d.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                vImageMax_Planar8(&src, &dst, nil, 0, 0, kernel, kernel, vImage_Flags(kvImageEdgeExtend))
            }
        }
        return out.map(Float.init)
    }

    static func morph(_ mask: [Bool], width w: Int, height h: Int, radius: Int, dilate: Bool) -> [Bool] {
        guard radius > 0 else { return mask }
        var bytes = mask.map { $0 ? UInt8(255) : 0 }
        var out = [UInt8](repeating: 0, count: w * h)
        let kernel = vImagePixelCount(radius * 2 + 1)
        bytes.withUnsafeMutableBytes { s in
            out.withUnsafeMutableBytes { d in
                var src = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                var dst = vImage_Buffer(data: d.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                if dilate {
                    vImageMax_Planar8(&src, &dst, nil, 0, 0, kernel, kernel, vImage_Flags(kvImageEdgeExtend))
                } else {
                    vImageMin_Planar8(&src, &dst, nil, 0, 0, kernel, kernel, vImage_Flags(kvImageEdgeExtend))
                }
            }
        }
        return out.map { $0 > 127 }
    }

    // MARK: - 纸面区域

    /// 纸面：开运算后与中心重叠最多的「像纸」连通块，再把被它围住的洞（文字、插图）补上。
    /// `outside` = 从画面四边能走到、又不属于纸面的像素（背景、手指、贴边的整幅插图）。nil = 找不到可信的纸面。
    func pageRegion() -> (page: [Bool], outside: [Bool])? {
        let w = width, h = height
        let radius = max(2, max(w, h) / 300)
        let opened = Self.morph(Self.morph(paperish, width: w, height: h, radius: radius, dilate: false),
                                width: w, height: h, radius: radius, dilate: true)
        // 连通块里选面积最大、并且碰到中心框的那一块（线稿页中心几乎全是笔画，不能按中心覆盖率选）
        var labels = [Int32](repeating: -1, count: w * h)
        var areas: [Int] = []
        var stack: [Int] = []
        for start in 0..<(w * h) where opened[start] && labels[start] < 0 {
            let label = Int32(areas.count)
            labels[start] = label
            stack.append(start)
            var area = 0
            while let j = stack.popLast() {
                area += 1
                let jx = j % w, jy = j / w
                if jx > 0, opened[j - 1], labels[j - 1] < 0 { labels[j - 1] = label; stack.append(j - 1) }
                if jx < w - 1, opened[j + 1], labels[j + 1] < 0 { labels[j + 1] = label; stack.append(j + 1) }
                if jy > 0, opened[j - w], labels[j - w] < 0 { labels[j - w] = label; stack.append(j - w) }
                if jy < h - 1, opened[j + w], labels[j + w] < 0 { labels[j + w] = label; stack.append(j + w) }
            }
            areas.append(area)
        }
        let cx0 = w * 3 / 10, cx1 = w * 7 / 10, cy0 = h * 3 / 10, cy1 = h * 7 / 10
        var touching = Set<Int32>()
        for y in cy0..<cy1 { for x in cx0..<cx1 where labels[y * w + x] >= 0 { touching.insert(labels[y * w + x]) } }
        guard let label = touching.max(by: { areas[Int($0)] < areas[Int($1)] }), areas[Int(label)] * 10 >= w * h else {
            return nil
        }
        let best = (label: label, hits: 0)
        let component = labels.map { $0 == best.label }

        // 从四边走不属于纸面的像素
        var outside = [Bool](repeating: false, count: w * h)
        func seed(_ i: Int) { if !component[i], !outside[i] { outside[i] = true; stack.append(i) } }
        for x in 0..<w { seed(x); seed((h - 1) * w + x) }
        for y in 0..<h { seed(y * w); seed(y * w + w - 1) }
        while let j = stack.popLast() {
            let jx = j % w, jy = j / w
            if jx > 0 { seed(j - 1) }
            if jx < w - 1 { seed(j + 1) }
            if jy > 0 { seed(j - w) }
            if jy < h - 1 { seed(j + w) }
        }
        return (outside.map { !$0 }, outside)
    }
}

/// 纸面某一边的背景证据
struct PageEdge {
    enum Side: Int, CaseIterable, Sendable { case left, top, right, bottom }

    var side: Side
    /// 沿这条边每个位置（行或列）上纸面离图边的深度（分析图像素）；0 = 纸贴边；nil = 太深（不是背景条，是插图或手指）
    var depths: [Double?]
    /// 拟合出的纸边：depth = a + b·t
    var line: (a: Double, b: Double)?
    /// 落在纸边上的位置占整条边的比例
    var coverage: Double
    /// 纸边外面的像素多数像背景（彩色床单、桌面、黑书脊），不是灰色阴影或印刷内容
    var backgroundLike: Bool
    /// 拟合内点的深度中位数
    var medianDepth: Double

    func lineDepth(at t: Double) -> Double? { line.map { $0.a + $0.b * t } }

    var hasEvidence: Bool { line != nil && backgroundLike }

    static func length(_ side: Side, width: Int, height: Int) -> Int {
        side == .left || side == .right ? height : width
    }

    static func across(_ side: Side, width: Int, height: Int) -> Int {
        side == .left || side == .right ? width : height
    }

    /// 边上位置 t、离这条图边的深度 d → 像素坐标
    static func point(_ side: Side, t: Int, depth d: Int, width: Int, height: Int) -> (x: Int, y: Int) {
        switch side {
        case .left: (d, t)
        case .right: (width - 1 - d, t)
        case .top: (t, d)
        case .bottom: (t, height - 1 - d)
        }
    }

    /// 每条边上找纸边。只在纸面离图边 0 < 深度 ≤ 25% 的位置取样，RANSAC 拟合直线
    static func fit(page: [Bool], outside: [Bool], features: PageFeatures) -> [PageEdge] {
        let w = features.width, h = features.height
        return Side.allCases.map { side in
            let length = Self.length(side, width: w, height: h)
            let across = Self.across(side, width: w, height: h)
            let maxDepth = across / 4
            var depths = [Double?](repeating: nil, count: length)
            var bgVotes = 0, outsideVotes = 0
            for t in 0..<length {
                var found: Int?
                for d in 0...maxDepth {
                    let p = point(side, t: t, depth: d, width: w, height: h)
                    let i = p.y * w + p.x
                    if page[i] { found = d; break }
                    if outside[i] {
                        outsideVotes += 1
                        if features.backgroundLike[i] { bgVotes += 1 }
                    }
                }
                if let found { depths[t] = Double(found) }
            }
            var edge = PageEdge(side: side, depths: depths, line: nil, coverage: 0,
                                backgroundLike: outsideVotes > 0 && bgVotes * 10 >= outsideVotes * 6, medianDepth: 0)
            let samples = depths.enumerated().compactMap { t, d -> (Double, Double)? in
                guard let d, d > 0 else { return nil }
                return (Double(t), d)
            }
            guard samples.count >= max(15, length / 10) else { return edge }
            let tolerance = max(2.0, Double(across) * 0.006)
            var rng = SplitMix(seed: UInt64(side.rawValue + 1) &* 0x9E37_79B9)
            var best: [(Double, Double)] = []
            for _ in 0..<160 {
                let a = samples[Int(rng.next() % UInt64(samples.count))]
                let b = samples[Int(rng.next() % UInt64(samples.count))]
                guard abs(a.0 - b.0) >= Double(length) * 0.05 else { continue }
                let slope = (b.1 - a.1) / (b.0 - a.0)
                guard abs(slope) <= 0.25 else { continue }
                let inliers = samples.filter { abs($0.1 - (a.1 + slope * ($0.0 - a.0))) <= tolerance }
                if inliers.count > best.count { best = inliers }
            }
            guard best.count >= max(15, length * 12 / 100), let line = leastSquares(best), abs(line.b) <= 0.25 else {
                return edge
            }
            edge.line = line
            edge.coverage = Double(best.count) / Double(length)
            let sorted = best.map(\.1).sorted()
            edge.medianDepth = sorted[sorted.count / 2]
            return edge
        }
    }

    static func leastSquares(_ points: [(Double, Double)]) -> (a: Double, b: Double)? {
        let n = Double(points.count)
        guard n >= 2 else { return nil }
        let sx = points.reduce(0) { $0 + $1.0 }, sy = points.reduce(0) { $0 + $1.1 }
        let sxx = points.reduce(0) { $0 + $1.0 * $1.0 }, sxy = points.reduce(0) { $0 + $1.0 * $1.1 }
        let det = n * sxx - sx * sx
        guard abs(det) > 1e-9 else { return (sy / n, 0) }
        let b = (n * sxy - sx * sy) / det
        return ((sy - b * sx) / n, b)
    }
}

/// 可复现的伪随机数（RANSAC 用，结果不随运行变化）
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - 补纸

/// 平滑的纸色场（推拉金字塔）：已知的纸像素向未知区域（手指、背景、原图外）平滑扩散，补出来没有灰圈和接缝。
struct PaperField {
    let width: Int
    let height: Int
    var r: [Float], g: [Float], b: [Float]

    init(features: PageFeatures, known: [Bool]) {
        let w = features.width, h = features.height
        width = w
        height = h
        var levels: [(w: Int, h: Int, r: [Float], g: [Float], b: [Float], n: [Float])] = []
        var cr = [Float](repeating: 0, count: w * h), cg = cr, cb = cr, cn = cr
        features.raster.pixels.withUnsafeBufferPointer { p in
            for i in 0..<(w * h) where known[i] {
                cr[i] = Float(p[i * 4]); cg[i] = Float(p[i * 4 + 1]); cb[i] = Float(p[i * 4 + 2]); cn[i] = 1
            }
        }
        levels.append((w, h, cr, cg, cb, cn))
        while let last = levels.last, last.w > 1 || last.h > 1 {
            let nw = max(1, (last.w + 1) / 2), nh = max(1, (last.h + 1) / 2)
            var r = [Float](repeating: 0, count: nw * nh), g = r, b = r, n = r
            for y in 0..<last.h {
                for x in 0..<last.w {
                    let i = y * last.w + x, o = (y / 2) * nw + x / 2
                    r[o] += last.r[i]; g[o] += last.g[i]; b[o] += last.b[i]; n[o] += last.n[i]
                }
            }
            levels.append((nw, nh, r, g, b, n))
        }
        // 最粗一层：全部已知像素的平均；一个都没有时用纸色
        var top = levels[levels.count - 1]
        if top.n[0] == 0 {
            top.r[0] = features.paper.r; top.g[0] = features.paper.g; top.b[0] = features.paper.b; top.n[0] = 1
        }
        var avgR = [top.r[0] / top.n[0]], avgG = [top.g[0] / top.n[0]], avgB = [top.b[0] / top.n[0]]
        var aw = 1, ah = 1
        for level in levels.dropLast().reversed() {
            var r = [Float](repeating: 0, count: level.w * level.h), g = r, b = r
            for y in 0..<level.h {
                for x in 0..<level.w {
                    let i = y * level.w + x
                    // 粗一层双线性上采样
                    let fx = (Float(x) + 0.5) / 2 - 0.5, fy = (Float(y) + 0.5) / 2 - 0.5
                    let x0 = max(0, min(aw - 1, Int(fx.rounded(.down)))), y0 = max(0, min(ah - 1, Int(fy.rounded(.down))))
                    let x1 = min(aw - 1, x0 + 1), y1 = min(ah - 1, y0 + 1)
                    let tx = max(0, min(1, fx - Float(x0))), ty = max(0, min(1, fy - Float(y0)))
                    func up(_ a: [Float]) -> Float {
                        let top = a[y0 * aw + x0] * (1 - tx) + a[y0 * aw + x1] * tx
                        let bottom = a[y1 * aw + x0] * (1 - tx) + a[y1 * aw + x1] * tx
                        return top * (1 - ty) + bottom * ty
                    }
                    let n = level.n[i]
                    let weight = min(1, n)
                    let ur = up(avgR), ug = up(avgG), ub = up(avgB)
                    if n > 0 {
                        r[i] = weight * level.r[i] / n + (1 - weight) * ur
                        g[i] = weight * level.g[i] / n + (1 - weight) * ug
                        b[i] = weight * level.b[i] / n + (1 - weight) * ub
                    } else {
                        r[i] = ur; g[i] = ug; b[i] = ub
                    }
                }
            }
            avgR = r; avgG = g; avgB = b; aw = level.w; ah = level.h
        }
        r = avgR
        g = avgG
        b = avgB
    }

    @inline(__always)
    func sample(x: Double, y: Double) -> (Float, Float, Float) {
        let fx = Float(x) - 0.5, fy = Float(y) - 0.5
        let x0 = max(0, min(width - 1, Int(fx.rounded(.down)))), y0 = max(0, min(height - 1, Int(fy.rounded(.down))))
        let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let tx = max(0, min(1, fx - Float(x0))), ty = max(0, min(1, fy - Float(y0)))
        let a = y0 * width + x0, b = y0 * width + x1, c = y1 * width + x0, d = y1 * width + x1
        let w00 = (1 - tx) * (1 - ty), w10 = tx * (1 - ty), w01 = (1 - tx) * ty, w11 = tx * ty
        return (r[a] * w00 + r[b] * w10 + r[c] * w01 + r[d] * w11,
                g[a] * w00 + g[b] * w10 + g[c] * w01 + g[d] * w11,
                self.b[a] * w00 + self.b[b] * w10 + self.b[c] * w01 + self.b[d] * w11)
    }
}
