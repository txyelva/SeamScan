import CoreGraphics
import Foundation

/// 整页修整：在提白（`ScanLook`）之前的彩色页上做
///
/// 1. **摆正**（`straighten`）：文字行 / 版心 / 框线的方向（投影轮廓最尖锐的角度）→ 旋转、剪切、梯形透视；
///    没有文字时用纸边；横排汉字再按「字距 / 字高」温和地补正比例
/// 2. **去手指 · 净边**（`cleanEdges`）：四边的床单、桌面、黑书脊、原图外的空白 → 裁掉或补成纸色；
///    贴边渗进来的邻页残字（隔着一条中缝线）→ 裁掉；从边上伸进来的手指（含指甲、指缘阴影，
///    也包括隔着一窄条床单伸进纸面的拇指）→ 用平滑的纸色补上
///
/// 安全：裁边永远不越过正文墨迹（留自然页边）；整幅贴边插图、灰色阴影不算背景；
/// 只有手指压住正文时 `needsRetake`。没有需要改的地方时返回原图（同一个对象）。
///
/// 输出几何只在提白和压平之前改变：文字识别用的就是修整后的图，压平坐标（`DewarpMapping`）照旧建立在它上面，
/// 所以 PDF 文字层、搜索高亮与显示的页面对齐。
public struct PagePolish: Sendable {
    public struct Options: Equatable, Hashable, Sendable {
        public var cleanEdges: Bool
        public var straighten: Bool

        public init(cleanEdges: Bool = true, straighten: Bool = true) {
            self.cleanEdges = cleanEdges
            self.straighten = straighten
        }
    }

    /// 做了什么（调试、验收和测试用）
    public struct Report: Sendable, Equatable {
        /// 补正前测到的倾角（度），nil = 没有可靠的方向
        public var skew: Double?
        /// 依据：text（文字 / 框线）、edges（纸边）、none
        public var source = "none"
        public var rotated = false
        public var keystone = false
        /// 竖向与横向方向的夹角差（度，剪切）
        public var shear = 0.0
        /// 横向比例补正（1 = 不变）
        public var aspectScale = 1.0
        public var fingers = 0
        /// 补正后画布上裁掉的比例：左、上、右、下
        public var insets: [Double] = [0, 0, 0, 0]
        /// 输出里补成纸色的面积比例
        public var filledFraction = 0.0
        /// 裁掉了左 / 右的邻页残边
        public var gutterTrimmed = false
        public var needsRetake = false

        public init() {}
    }

    public struct Result: Sendable {
        public let image: CGImage
        public let needsRetake: Bool
        public let report: Report
    }

    /// 分析图长边（审片预览 1200 px 时不再缩小）
    public var analysisLongSide = 1200
    /// 印刷汉字「字距 / 字高」的正常范围中心（字高按行投影半高量，分析图长边 1200 px）。
    /// 密排的方块字约 1.08–1.10（字面约占字身 9 成），带字距或字面大的约 0.98–1.0
    public var glyphAspectReference = 1.05
    /// 在参考值 ±这个比例以内都算正常，不动
    public var aspectTolerance = 0.07
    /// 超出正常范围时只拉回到范围边上（不按参考值硬拉），最多补这么多
    public var maximumAspectCorrection = 0.12

    public init() {}

    public func apply(to image: CGImage, options: Options = Options()) throws -> Result {
        var report = Report()
        let unchanged = Result(image: image, needsRetake: false, report: report)
        guard options.cleanEdges || options.straighten, image.width >= 64, image.height >= 64,
              let small = PageRaster(image, maxLongSide: analysisLongSide),
              !small.hasBroadColorArtwork else { return unchanged }
        try Task.checkCancellation()
        guard let before = PageFeatures(small) else { return unchanged }

        var transform = PageTransform.identity
        var canvas = (width: small.width, height: small.height)
        var plan: PageGeometry.Plan?
        if options.straighten {
            let region = before.pageRegion()
            let edges = region.map { PageEdge.fit(page: $0.page, outside: $0.outside, features: before) } ?? []
            let geometry = PageGeometry.plan(features: before, ink: Self.contentInk(before, region: region), edges: edges)
            plan = geometry
            report.skew = geometry.skew
            report.source = geometry.source.rawValue
            report.keystone = geometry.keystone
            report.shear = geometry.shear
            transform = geometry.transform
            canvas = geometry.size
        }
        try Task.checkCancellation()

        func warp(_ t: PageTransform, _ size: (width: Int, height: Int)) -> PageFeatures? {
            guard !t.isNearIdentity(), let inverse = t.inverse else { return PageFeatures(small) }
            let warped = small.warped(inverse: inverse, width: size.width, height: size.height)
            return PageFeatures(warped.raster, valid: warped.valid)
        }
        guard var after = warp(transform, canvas) else { return unchanged }

        if let plan, !plan.vertical,
           let residual = PageGeometry.residualBodyCorrection(after.raster),
           let fitted = PageGeometry.canvas(residual.transform * transform, width: small.width, height: small.height),
           let rewarped = warp(fitted.transform, fitted.size) {
            transform = fitted.transform
            canvas = fitted.size
            after = rewarped
            report.shear += residual.shear
            report.keystone = report.keystone || residual.keystone
        }
        try Task.checkCancellation()

        // 比例：横排汉字字身是方的
        if let plan, plan.source == .text, !plan.vertical {
            let ink = Self.contentInk(after, region: after.pageRegion())
            if let aspect = PageGeometry.glyphAspect(ink: ink, width: after.width, height: after.height) {
                let low = glyphAspectReference * (1 - aspectTolerance), high = glyphAspectReference * (1 + aspectTolerance)
                let target = min(high, max(low, aspect.ratio))
                let sx = target / aspect.ratio
                if abs(sx - 1) >= 0.01, abs(sx - 1) <= maximumAspectCorrection {
                    let scaled = PageTransform.scale(sx, 1) * transform
                    let size = (width: Int((Double(canvas.width) * sx).rounded()), height: canvas.height)
                    if let rewarped = warp(scaled, size) {
                        transform = scaled
                        canvas = size
                        after = rewarped
                        report.aspectScale = sx
                    }
                }
            }
        }
        report.rotated = !transform.isNearIdentity()
        try Task.checkCancellation()

        let cleanup = Self.cleanup(after, cleanEdges: options.cleanEdges)
        report.fingers = cleanup.fingers
        report.needsRetake = cleanup.needsRetake
        report.gutterTrimmed = cleanup.gutterTrimmed
        report.insets = [cleanup.insets[0] / Double(after.width), cleanup.insets[1] / Double(after.height),
                         cleanup.insets[2] / Double(after.width), cleanup.insets[3] / Double(after.height)]
        report.filledFraction = cleanup.filledFraction
        let identity = transform.isNearIdentity()
        if identity, !cleanup.fill.contains(true), cleanup.insets.allSatisfy({ $0 < 0.5 }) {
            return Result(image: image, needsRetake: cleanup.needsRetake, report: report)
        }
        try Task.checkCancellation()
        guard let full = small.width == image.width && small.height == image.height ? small : PageRaster(image) else {
            throw ScanError.processingFailed
        }
        let scale = (x: Double(full.width) / Double(small.width), y: Double(full.height) / Double(small.height))
        let output = try Self.render(full: full, scale: scale, transform: identity ? nil : transform,
                                     features: after, cleanup: cleanup)
        return Result(image: output, needsRetake: cleanup.needsRetake, report: report)
    }

    /// 页面的倾角（验收和测试用）：文字行 / 竖排列 / 框线里方向性更强的那个
    public struct Skew: Sendable, Equatable {
        public var degrees: Double
        public var contrast: Double
        public var vertical: Bool
    }

    public func measureSkew(_ image: CGImage) -> Skew? {
        guard let small = PageRaster(image, maxLongSide: analysisLongSide) else { return nil }
        guard let features = PageFeatures(small) else { return nil }
        let ink = Self.contentInk(features, region: features.pageRegion())
        let (points, _) = PageGeometry.points(mask: ink, width: features.width, height: features.height)
        let extent = Float((Double(features.width * features.width + features.height * features.height)).squareRoot() / 2) + 2
        let estimates = [false, true].compactMap { vertical in
            PageGeometry.estimate(points, vertical: vertical, extent: extent).map { (vertical, $0) }
        }
        guard let best = estimates.max(by: { $0.1.contrast < $1.1.contrast }),
              best.1.contrast >= PageGeometry.reliableContrast else { return nil }
        return Skew(degrees: best.1.angle, contrast: best.1.contrast, vertical: best.0)
    }

    // MARK: - 墨迹

    /// 估方向用的墨迹：纸面内（向里收一点，避开纸边本身）、不是皮肤和背景
    static func contentInk(_ f: PageFeatures, region: (page: [Bool], outside: [Bool])?) -> [Bool] {
        let w = f.width, h = f.height
        var inside: [Bool]
        if let region {
            inside = PageFeatures.morph(region.page, width: w, height: h, radius: max(3, max(w, h) / 100), dilate: false)
        } else {
            let bx = w * 3 / 100, by = h * 3 / 100
            inside = (0..<(w * h)).map { i in
                let x = i % w, y = i / w
                return x >= bx && x < w - bx && y >= by && y < h - by
            }
        }
        // 贴着图边的一圈不算（纸边阴影、截取边界）
        let bx = max(2, w / 100), by = max(2, h / 100)
        return (0..<(w * h)).map { i in
            let x = i % w, y = i / w
            guard x >= bx, x < w - bx, y >= by, y < h - by else { return false }
            return inside[i] && f.ink[i] && f.valid[i] && !f.skin[i] && !(f.backgroundLike[i] && f.lum[i] >= 0.3 * f.paperLum)
        }
    }

    // MARK: - 净边

    struct Cleanup {
        var fill: [Bool]
        /// 分析画布上要裁掉的像素：左、上、右、下
        var insets: [Double]
        var fingers: Int
        var needsRetake: Bool
        var gutterTrimmed: Bool
        var filledFraction: Double
        var known: [Bool]
    }

    static func cleanup(_ f: PageFeatures, cleanEdges: Bool) -> Cleanup {
        let w = f.width, h = f.height, n = w * h
        var fill = f.valid.map { !$0 }
        var insets = [0.0, 0, 0, 0]
        var fingers = 0, needsRetake = false, gutterTrimmed = false
        let region = cleanEdges ? f.pageRegion() : nil
        var fingerMask = [Bool](repeating: false, count: n)
        var deepFingers = [Bool](repeating: false, count: n)
        var edges: [PageEdge] = []
        var gutters: [Int?] = [nil, nil, nil, nil]

        if let region {
            edges = PageEdge.fit(page: region.page, outside: region.outside, features: f)
            (fingerMask, fingers, deepFingers) = findFingers(f, outside: region.outside)
            gutters[PageEdge.Side.left.rawValue] = residue(f, rightSide: false)
            gutters[PageEdge.Side.right.rawValue] = residue(f, rightSide: true)

            // 背景带：有背景证据的边，从图边到纸边（贴着实际轮廓，弯的纸边也能清干净）再往里一点
            for edge in edges where edge.hasEvidence {
                let length = PageEdge.length(edge.side, width: w, height: h)
                let across = PageEdge.across(edge.side, width: w, height: h)
                for t in 0..<length {
                    let lineDepth = max(0, edge.lineDepth(at: Double(t)) ?? 0)
                    var envelope = lineDepth
                    if let d = edge.depths[t], d > 0, d <= lineDepth + 0.06 * Double(across) { envelope = max(envelope, d) }
                    let band = min(across - 1, Int((envelope + 0.01 * Double(across)).rounded(.up)))
                    guard band >= 0 else { continue }
                    for depth in 0...band {
                        let p = PageEdge.point(edge.side, t: t, depth: depth, width: w, height: h)
                        if region.outside[p.y * w + p.x] { fill[p.y * w + p.x] = true }
                    }
                }
            }
            // 贴着四边的背景块（床单三角、暗角）：多数像素像背景、几乎都在靠边 12% 以内 → 靠边那部分补纸。
            // 邻页残边那几列反正要裁掉，先拿开（不然残边的纸把两头的床单角连成一大块「像纸」的外侧）
            var outside = region.outside
            let leftStrip = gutters[0] ?? 0, rightStrip = gutters[2] ?? 0
            if leftStrip > 0 || rightStrip > 0 {
                for y in 0..<h {
                    for x in 0..<min(w, leftStrip) { outside[y * w + x] = false }
                    for x in max(0, w - rightStrip)..<w { outside[y * w + x] = false }
                }
            }
            // 往外多补 2 px（楔块尖、羽化边上的残色），不碰墨迹
            var wedges = [Bool](repeating: false, count: n)
            for i in Self.borderBackground(f, outside: outside) { wedges[i] = true }
            if wedges.contains(true) {
                let grown = PageFeatures.morph(wedges, width: w, height: h, radius: 2, dilate: true)
                for i in 0..<n where grown[i] && (wedges[i] || !f.ink[i] || region.outside[i]) { fill[i] = true }
            }
            for i in 0..<n where fingerMask[i] { fill[i] = true }
            // 补好的床单角、手指不再算残边（只剩真正的邻页残字、中缝线）
            gutters[PageEdge.Side.left.rawValue] = residue(f, rightSide: false, ignoring: fill)
            gutters[PageEdge.Side.right.rawValue] = residue(f, rightSide: true, ignoring: fill)
        }

        // 正文范围（裁边不越过）
        let excluded = PageFeatures.morph(fill, width: w, height: h, radius: max(2, min(w, h) / 60), dilate: true)
        var columns = [Int](repeating: 0, count: w), rows = [Int](repeating: 0, count: h)
        let leftLimit = gutters[0] ?? 0, rightLimit = w - (gutters[2] ?? 0)
        for y in 0..<h {
            for x in leftLimit..<max(leftLimit, rightLimit) {
                let i = y * w + x
                guard f.ink[i], f.valid[i], !excluded[i], region.map({ $0.page[i] }) ?? true else { continue }
                columns[x] += 1
                rows[y] += 1
            }
        }
        let inkLeft = columns.firstIndex { $0 >= 2 }, inkRight = columns.lastIndex { $0 >= 2 }
        let inkTop = rows.firstIndex { $0 >= 2 }, inkBottom = rows.lastIndex { $0 >= 2 }

        let anyDeep = deepFingers.contains(true)
        if fingers > 0 || anyDeep, let l = inkLeft, let r = inkRight, let t = inkTop, let b = inkBottom {
            let covering = anyDeep ? zip(fingerMask, deepFingers).map { $0 || $1 } : fingerMask
            needsRetake = Self.fingerCoversText(f, fingerMask: covering, box: (l, t, r, b))
        }

        // 每条边裁多少：纸边（覆盖一半以上的直边）、邻页残边、原图外的空白；都不越过正文
        for side in PageEdge.Side.allCases {
            let across = PageEdge.across(side, width: w, height: h)
            let length = PageEdge.length(side, width: w, height: h)
            var inset = 0.0
            if cleanEdges, let edge = edges.first(where: { $0.side == side }), edge.hasEvidence, edge.coverage >= 0.5 {
                inset = edge.medianDepth + max(1, 0.003 * Double(across))
            }
            if let g = gutters[side.rawValue] {
                inset = max(inset, Double(g))
            }
            // 原图外的空白：裁到这一行（列）里空白不超过 15%
            for depth in 0..<(across / 4) {
                var invalid = 0
                for t in 0..<length {
                    let p = PageEdge.point(side, t: t, depth: depth, width: w, height: h)
                    if !f.valid[p.y * w + p.x] { invalid += 1 }
                }
                if invalid * 100 <= length * 15 { inset = max(inset, Double(depth)); break }
            }
            let margin = max(3, 0.012 * Double(across))
            let inkEdge: Int? = switch side {
            case .left: inkLeft
            case .right: inkRight.map { w - 1 - $0 }
            case .top: inkTop
            case .bottom: inkBottom.map { h - 1 - $0 }
            }
            if let inkEdge { inset = min(inset, Double(inkEdge) - margin) }
            inset = max(0, min(inset, Double(across) * 0.25))
            if side == .left || side == .right, let g = gutters[side.rawValue], inset >= Double(g) - 0.5 { gutterTrimmed = true }
            insets[side.rawValue] = inset.rounded()
        }

        // 收尾：有背景证据的边，裁完后最外一圈（不超过 1.2%，不碰正文）里不像纸的像素补纸（纸边阴影线、楔块尖）
        if cleanEdges {
            let x0 = Int(insets[0]), x1 = w - Int(insets[2]), y0 = Int(insets[1]), y1 = h - Int(insets[3])
            for side in PageEdge.Side.allCases where x1 > x0 && y1 > y0 {
                let edge = edges.first { $0.side == side }
                let across = PageEdge.across(side, width: w, height: h)
                let margin = max(3, Int(0.012 * Double(across)))
                var band = max(1, across * 12 / 1000)
                // 这条边上已经补过床单角（楔块尖贴着这条边）也算有背景
                let touched: Bool = switch side {
                case .left: (y0..<y1).contains { fill[$0 * w + x0] }
                case .right: (y0..<y1).contains { fill[$0 * w + x1 - 1] }
                case .top: (x0..<x1).contains { fill[y0 * w + $0] }
                case .bottom: (x0..<x1).contains { fill[(y1 - 1) * w + $0] }
                }
                let evidence = (edge?.hasEvidence ?? false) || gutters[side.rawValue] != nil || insets[side.rawValue] > 0
                    || touched
                guard evidence else { continue }
                switch side {
                case .left: if let l = inkLeft { band = min(band, l - margin - x0) }
                case .right: if let r = inkRight { band = min(band, x1 - 1 - r - margin) }
                case .top: if let t = inkTop { band = min(band, t - margin - y0) }
                case .bottom: if let b = inkBottom { band = min(band, y1 - 1 - b - margin) }
                }
                guard band > 0 else { continue }
                let (xa, xb, ya, yb): (Int, Int, Int, Int) = switch side {
                case .left: (x0, x0 + band, y0, y1)
                case .right: (x1 - band, x1, y0, y1)
                case .top: (x0, x1, y0, y0 + band)
                case .bottom: (x0, x1, y1 - band, y1)
                }
                for y in max(0, ya)..<min(h, yb) {
                    for x in max(0, xa)..<min(w, xb) {
                        let i = y * w + x
                        if !(f.paperish[i] && f.lum[i] >= 0.88 * f.localPaper[i]) { fill[i] = true }
                    }
                }
            }
        }

        if cleanEdges { EdgeCleanup.isolatedBands(in: f, fill: &fill) }

        // 平滑纸色场的取样点：纸面里、不在要补的区域附近、不是墨迹和阴影
        // （离补的区域远一点、色度贴近纸：楔块斜边上的抗锯齿、床单反光不混进纸色）
        let near = PageFeatures.morph(fill, width: w, height: h, radius: max(4, min(w, h) / 150), dilate: true)
        let known = (0..<n).map { i in
            f.valid[i] && !near[i] && !f.ink[i] && f.lum[i] >= 0.85 * f.localPaper[i] && (region?.page[i] ?? true)
                && f.chroma(i) <= 0.05
        }
        let x0 = Int(insets[0]), x1 = w - Int(insets[2]), y0 = Int(insets[1]), y1 = h - Int(insets[3])
        var filled = 0
        if x1 > x0, y1 > y0 {
            for y in y0..<y1 { for x in x0..<x1 where fill[y * w + x] { filled += 1 } }
        }
        let area = max(1, (x1 - x0) * (y1 - y0))
        return Cleanup(fill: fill, insets: insets, fingers: fingers, needsRetake: needsRetake, gutterTrimmed: gutterTrimmed,
                       filledFraction: Double(filled) / Double(area), known: known)
    }

    /// 从边上伸进来的手指：与「纸面外」相连的肤色块（贴边，或隔着一窄条床单），
    /// 再向外长出指甲和指缘阴影（不是纸、也不是黑色墨迹的像素，限定在手指周围）
    ///
    /// 伸进来超过 35% 的大块手指不补（补出来的是一大片假纸），放进 `deep`，只用来判断要不要重拍。
    static func findFingers(_ f: PageFeatures, outside: [Bool]) -> (mask: [Bool], count: Int, deep: [Bool]) {
        let w = f.width, h = f.height, n = w * h
        var mask = [Bool](repeating: false, count: n)
        var deep = [Bool](repeating: false, count: n)
        var seen = [Bool](repeating: false, count: n)
        let minimumArea = max(40, n * 4 / 10_000)
        let reach = max(4, min(w, h) * 3 / 100)
        var count = 0
        var stack: [Int] = []
        func chroma(_ i: Int) -> Float { f.chroma(i) }
        for start in 0..<n where f.skin[start] && outside[start] && !seen[start] {
            var component: [Int] = []
            seen[start] = true
            stack.append(start)
            while let j = stack.popLast() {
                component.append(j)
                let x = j % w, y = j / w
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let xx = x + dx, yy = y + dy
                        guard xx >= 0, yy >= 0, xx < w, yy < h else { continue }
                        let k = yy * w + xx
                        if f.skin[k], !seen[k] { seen[k] = true; stack.append(k) }
                    }
                }
            }
            guard component.count >= minimumArea, component.count * 100 <= n * 8 else { continue }
            // 手指：从某条图边伸进来不超过 35%，块里几乎没有深色笔画（整幅古画、照片肤色多但笔画密）
            var minX = w, maxX = 0, minY = h, maxY = 0
            for j in component { let x = j % w, y = j / w; minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
            var strokes = 0
            for y in minY...maxY { for x in minX...maxX where f.ink[y * w + x] && !f.skin[y * w + x] { strokes += 1 } }
            guard strokes * 100 <= (maxX - minX + 1) * (maxY - minY + 1) * 6 else { continue }
            let reachesIn = min(maxX + 1, w - minX) * 100 <= w * 35 || min(maxY + 1, h - minY) * 100 <= h * 35
            guard reachesIn else {
                for j in component { deep[j] = true }
                continue
            }
            count += 1
            // 长出指甲、指缘阴影（BFS 距离限定）
            var frontier = component
            var grown = Set<Int>(component)
            for _ in 0..<reach {
                var next: [Int] = []
                for j in frontier {
                    let x = j % w, y = j / w
                    for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        let xx = x + dx, yy = y + dy
                        guard xx >= 0, yy >= 0, xx < w, yy < h else { continue }
                        let k = yy * w + xx
                        guard !grown.contains(k), f.valid[k] else { continue }
                        let dark = f.lum[k] < 0.45 * f.paperLum && chroma(k) < 0.1
                        let notPaper = f.skin[k] || chroma(k) > 0.05 || f.lum[k] < 0.9 * f.localPaper[k]
                        guard !dark, notPaper else { continue }
                        grown.insert(k)
                        next.append(k)
                    }
                }
                if next.isEmpty { break }
                frontier = next
            }
            for j in grown { mask[j] = true }
        }
        guard count > 0 else { return (mask, 0, deep) }
        return (PageFeatures.morph(mask, width: w, height: h, radius: 2, dilate: true), count, deep)
    }

    /// 手指压住正文：手指伸进正文范围，并且紧挨着手指的正文里有字（字被手指截断）
    static func fingerCoversText(_ f: PageFeatures, fingerMask: [Bool], box: (Int, Int, Int, Int)) -> Bool {
        let w = f.width, h = f.height
        let insetX = w * 15 / 1000, insetY = h * 15 / 1000
        let x0 = box.0 + insetX, x1 = box.2 - insetX, y0 = box.1 + insetY, y1 = box.3 - insetY
        guard x1 > x0, y1 > y0 else { return false }
        var inside = 0
        for y in y0...y1 { for x in x0...x1 where fingerMask[y * w + x] { inside += 1 } }
        guard inside >= w * h * 2 / 1000 else { return false }
        let ring = PageFeatures.morph(fingerMask, width: w, height: h, radius: max(3, min(w, h) / 70), dilate: true)
        var ringCount = 0, inkCount = 0
        for y in y0...y1 {
            for x in x0...x1 {
                let i = y * w + x
                guard ring[i], !fingerMask[i] else { continue }
                ringCount += 1
                if f.ink[i] { inkCount += 1 }
            }
        }
        return ringCount > 0 && inkCount * 50 >= ringCount
    }

    /// 外侧连通块里像背景（彩色床单、黑书脊、暗角）、并且几乎都贴着四边的那些：返回其中靠边 12% 以内的像素
    static func borderBackground(_ f: PageFeatures, outside: [Bool]) -> [Int] {
        let w = f.width, h = f.height, n = w * h
        let bandX = max(2, w * 12 / 100), bandY = max(2, h * 12 / 100)
        func inBand(_ i: Int) -> Bool {
            let x = i % w, y = i / w
            return x < bandX || x >= w - bandX || y < bandY || y >= h - bandY
        }
        var seen = [Bool](repeating: false, count: n)
        var result: [Int] = []
        var stack: [Int] = []
        for start in 0..<n where outside[start] && !seen[start] {
            var component: [Int] = []
            seen[start] = true
            stack.append(start)
            while let j = stack.popLast() {
                component.append(j)
                let x = j % w, y = j / w
                if x > 0, outside[j - 1], !seen[j - 1] { seen[j - 1] = true; stack.append(j - 1) }
                if x < w - 1, outside[j + 1], !seen[j + 1] { seen[j + 1] = true; stack.append(j + 1) }
                if y > 0, outside[j - w], !seen[j - w] { seen[j - w] = true; stack.append(j - w) }
                if y < h - 1, outside[j + w], !seen[j + w] { seen[j + w] = true; stack.append(j + w) }
            }
            // 太小的是贴边的字，不动
            guard component.count * 1000 >= n else { continue }
            var background = 0, banded = 0
            for j in component {
                // 背景色，或者比纸暗的灰（纸叠的边、暗角）
                if f.backgroundLike[j] || (!f.paperish[j] && f.lum[j] < 0.85 * f.paperLum) { background += 1 }
                if inBand(j) { banded += 1 }
            }
            guard background * 2 >= component.count, banded * 4 >= component.count * 3 else { continue }
            result.append(contentsOf: component.filter(inBand))
        }
        return result
    }

    /// 左（右）边贴边渗进来的残边：邻页残字、花边、纸叠的边、中缝线。贴着图边、宽不过 5%、里面有字或背景色
    /// （不是一条均匀的灰色阴影），和正文之间隔着一段空白页边。返回从图边算起要裁掉的像素
    static func residue(_ f: PageFeatures, rightSide: Bool, ignoring: [Bool]? = nil) -> Int? {
        let w = f.width, h = f.height
        guard w >= 100 else { return nil }
        let y0 = h / 20, y1 = h - h / 20
        let rows = Double(y1 - y0)
        func x(_ d: Int) -> Int { rightSide ? w - 1 - d : d }
        func column(_ d: Int) -> (occupied: Bool, textured: Bool) {
            var ink = 0, dark = 0, background = 0
            for y in y0..<y1 {
                let i = y * w + x(d)
                if let ignoring, ignoring[i] { continue }
                if f.ink[i] { ink += 1 }
                if f.lum[i] < 0.75 * f.paperLum { dark += 1 }
                if f.backgroundLike[i] { background += 1 }
            }
            let fi = Double(ink) / rows, fd = Double(dark) / rows, fb = Double(background) / rows
            let textured = fb >= 0.05 || (fi >= 0.01 && fi <= 0.85)
            return (textured || fd >= 0.02 || fi >= 0.01, textured)
        }
        let limit = w * 6 / 100
        let columns = (0..<limit).map(column)
        let touch = max(2, w * 3 / 1000)
        guard let first = columns.firstIndex(where: \.occupied), first <= touch else { return nil }
        let allowance = max(1, w * 4 / 1000)
        let need = max(3, w / 100)
        var end = first, d = first
        while true {
            var misses = 0
            while d < limit {
                if columns[d].occupied { end = d; misses = 0 } else { misses += 1; if misses > allowance { break } }
                d += 1
            }
            guard end <= w * 5 / 100 else { return nil }
            // 之后要有一段空白页边；残字和中缝线之间的小空隙不算
            var gap = 0
            d = end + 1
            while d < w / 2, gap < need {
                let c = d < limit ? columns[d] : column(d)
                if c.occupied { break }
                gap += 1
                d += 1
            }
            if gap >= need { break }
            guard d <= w * 5 / 100 else { return nil }
        }
        guard (first...end).filter({ columns[$0].textured }).count >= 2 else { return nil }
        return end + 2
    }

    // MARK: - 全分辨率输出

    /// 分析图上的连续坐标 × scale = 原图连续坐标
    static func render(full: PageRaster, scale: (x: Double, y: Double), transform: PageTransform?, features f: PageFeatures,
                       cleanup: Cleanup) throws -> CGImage {
        let frameWidth = transform == nil ? full.width : Int((Double(f.width) * scale.x).rounded())
        let frameHeight = transform == nil ? full.height : Int((Double(f.height) * scale.y).rounded())
        let x0 = Int((cleanup.insets[0] * scale.x).rounded()), y0 = Int((cleanup.insets[1] * scale.y).rounded())
        let x1 = frameWidth - Int((cleanup.insets[2] * scale.x).rounded())
        let y1 = frameHeight - Int((cleanup.insets[3] * scale.y).rounded())
        guard x1 - x0 >= 16, y1 - y0 >= 16 else { throw ScanError.processingFailed }
        let ow = x1 - x0, oh = y1 - y0
        var output: PageRaster
        if let transform {
            guard let analysisInverse = transform.inverse else { throw ScanError.processingFailed }
            let inverse = PageTransform.scale(scale.x, scale.y) * analysisInverse * PageTransform.scale(1 / scale.x, 1 / scale.y)
            output = full.warped(inverse: inverse, width: ow, height: oh, offset: (Double(x0), Double(y0))).raster
        } else {
            var pixels = [UInt8](repeating: 255, count: ow * oh * 4)
            full.pixels.withUnsafeBufferPointer { source in
                pixels.withUnsafeMutableBufferPointer { target in
                    for y in 0..<oh {
                        let from = ((y + y0) * full.width + x0) * 4
                        target.baseAddress!.advanced(by: y * ow * 4)
                            .update(from: source.baseAddress!.advanced(by: from), count: ow * 4)
                    }
                }
            }
            output = PageRaster(width: ow, height: oh, pixels: pixels)
        }

        guard cleanup.fill.contains(true) else {
            guard let image = output.makeImage() else { throw ScanError.processingFailed }
            return image
        }
        // 补纸：遮罩羽化（放大 1 px 再 3×3 平均），按平滑纸色场混合
        let w = f.width, h = f.height
        let grown = PageFeatures.morph(cleanup.fill, width: w, height: h, radius: 1, dilate: true)
        var alpha = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var s: Float = 0, c: Float = 0
                for yy in max(0, y - 1)...min(h - 1, y + 1) {
                    for xx in max(0, x - 1)...min(w - 1, x + 1) { s += grown[yy * w + xx] ? 1 : 0; c += 1 }
                }
                alpha[y * w + x] = s / c
            }
        }
        let field = PaperField(features: f, known: cleanup.known)
        output.pixels.withUnsafeMutableBufferPointer { target in
            alpha.withUnsafeBufferPointer { a in
                let dst = UnsafeSendable(target.baseAddress!)
                let al = UnsafeSendable(a.baseAddress!)
                let chunks = max(1, min(oh, ProcessInfo.processInfo.activeProcessorCount * 4))
                DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                    let ya = oh * chunk / chunks, yb = oh * (chunk + 1) / chunks
                    for y in ya..<yb {
                        let ay = (Double(y + y0) + 0.5) / scale.y
                        for x in 0..<ow {
                            let ax = (Double(x + x0) + 0.5) / scale.x
                            // 遮罩双线性取样
                            let fx = ax - 0.5, fy = ay - 0.5
                            let ix = max(0, min(w - 1, Int(fx.rounded(.down)))), iy = max(0, min(h - 1, Int(fy.rounded(.down))))
                            let jx = min(w - 1, ix + 1), jy = min(h - 1, iy + 1)
                            let tx = Float(max(0, min(1, fx - Double(ix)))), ty = Float(max(0, min(1, fy - Double(iy))))
                            let m = al.pointer[iy * w + ix] * (1 - tx) * (1 - ty) + al.pointer[iy * w + jx] * tx * (1 - ty)
                                + al.pointer[jy * w + ix] * (1 - tx) * ty + al.pointer[jy * w + jx] * tx * ty
                            guard m > 0.004 else { continue }
                            let (r, g, b) = field.sample(x: ax, y: ay)
                            let o = (y * ow + x) * 4
                            dst.pointer[o] = UInt8(max(0, min(255, Float(dst.pointer[o]) * (1 - m) + r * m + 0.5)))
                            dst.pointer[o + 1] = UInt8(max(0, min(255, Float(dst.pointer[o + 1]) * (1 - m) + g * m + 0.5)))
                            dst.pointer[o + 2] = UInt8(max(0, min(255, Float(dst.pointer[o + 2]) * (1 - m) + b * m + 0.5)))
                        }
                    }
                }
            }
        }
        guard let image = output.makeImage() else { throw ScanError.processingFailed }
        return image
    }
}
