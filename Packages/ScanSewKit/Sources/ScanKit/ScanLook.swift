import Accelerate
import CoreGraphics
import Foundation

/// 一键扫描件的三种输出。三种都会先去阴影、去色偏（architecture.md §7）。
public enum ScanLookMode: String, Sendable, CaseIterable {
    /// 彩色：纸变白、字变黑，插图和印章保留颜色
    case color
    /// 灰度
    case grayscale
    /// 黑白：在压平光照后的图上做全局阈值，阴影里的字不会被切碎
    case blackWhite
}

/// 一键扫描件（M6-1）：估计纸面光照 → 逐通道背景除法 → 白点/黑点曲线 → 按模式输出。
///
/// 只用 Accelerate 和 Core Graphics，可以在 macOS 上直接测试。
/// 内存：一张 RGBX 工作图（12 MP 约 48 MB）+ 约 1/16 大小的纸色图。
public struct ScanLook: Sendable {
    /// 估计纸色时把图缩到长边不超过这个值（整数倍缩小）。
    public var analysisLongSide = 1024
    /// 文字笔画去除半径，占分析图长边的比例。要大于最粗的笔画，小于插图。
    public var strokeRadiusFraction = 0.012
    /// 最大提亮倍数：阴影极深时不无限放大噪点。
    public var maxGain: Float = 6
    /// 判断深色孤岛时「周围的纸」取多大范围，占分析图长边的比例
    var islandRadiusFraction = 0.04

    public init() {}

    public func apply(_ image: CGImage, mode: ScanLookMode) throws -> CGImage {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = ctx.data
        else { throw ScanError.processingFailed }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let paper = estimatePaper(pixels, width: width, height: height, protectPictures: mode == .color)
        normalize(pixels, width: width, height: height, paper: paper, mode: mode)
        guard let output = ctx.makeImage() else { throw ScanError.processingFailed }
        return output
    }

    // MARK: - 7.1 光照估计

    /// 低分辨率的纸色图，每个通道 0...255。
    struct PaperMap {
        var width: Int
        var height: Int
        /// 缩小倍数（原图 factor×factor 个像素对应 1 个）
        var factor: Int
        var planes: [[Float]]
        /// 被判定为纸的比例（调试和测试用）
        var paperFraction: Double
        /// 色度突变密度（见 `colorEdgeDensity`，调试和测试用）
        var colorEdges: Double = 0
        /// 图像保护权重，沿用纸色图的采样坐标。普通文字页为空。
        var picture: [Float] = []
        /// 满版彩图只使用全局温和校正。
        var fullBleed = false
    }

    func estimatePaper(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int,
                       protectPictures: Bool = false) -> PaperMap {
        let factor = max(1, Int((Double(max(width, height)) / Double(analysisLongSide)).rounded(.up)))
        let sw = (width + factor - 1) / factor
        let sh = (height + factor - 1) / factor
        let count = sw * sh

        // 1. 整数倍平均缩小（不用 Lanczos：阴影硬边处的振铃会变成亮暗条纹）
        var sumR = [UInt32](repeating: 0, count: count)
        var sumG = [UInt32](repeating: 0, count: count)
        var sumB = [UInt32](repeating: 0, count: count)
        var hits = [UInt32](repeating: 0, count: count)
        let column = (0..<width).map { $0 / factor }
        sumR.withUnsafeMutableBufferPointer { r in
            sumG.withUnsafeMutableBufferPointer { g in
                sumB.withUnsafeMutableBufferPointer { b in
                    hits.withUnsafeMutableBufferPointer { n in
                        column.withUnsafeBufferPointer { col in
                            for y in 0..<height {
                                let rowBase = (y / factor) * sw
                                let src = pixels + y * width * 4
                                for x in 0..<width {
                                    let i = rowBase + col[x]
                                    let p = src + x * 4
                                    r[i] &+= UInt32(p[0]); g[i] &+= UInt32(p[1]); b[i] &+= UInt32(p[2])
                                    n[i] &+= 1
                                }
                            }
                        }
                    }
                }
            }
        }
        let sums = [sumR, sumG, sumB]
        var small = [[UInt8]](repeating: [UInt8](repeating: 0, count: count), count: 3)
        for c in 0..<3 {
            for i in 0..<count { small[c][i] = UInt8(min(255, sums[c][i] / max(1, hits[i]))) }
        }

        let unclosed = protectPictures ? small : []

        // 2. 形态学闭运算（先最大值再最小值）：去掉比核小的深色笔画，保留阴影边缘的位置
        let radius = max(1, Int((Double(max(sw, sh)) * strokeRadiusFraction).rounded()))
        let kernel = vImagePixelCount(radius * 2 + 1)
        var closed = [[Float]](repeating: [], count: 3)
        for c in 0..<3 {
            var tmp = [UInt8](repeating: 0, count: count)
            small[c].withUnsafeMutableBytes { srcBytes in
                tmp.withUnsafeMutableBytes { tmpBytes in
                    var src = vImage_Buffer(data: srcBytes.baseAddress, height: vImagePixelCount(sh),
                                            width: vImagePixelCount(sw), rowBytes: sw)
                    var mid = vImage_Buffer(data: tmpBytes.baseAddress, height: vImagePixelCount(sh),
                                            width: vImagePixelCount(sw), rowBytes: sw)
                    vImageMax_Planar8(&src, &mid, nil, 0, 0, kernel, kernel, vImage_Flags(kvImageNoFlags))
                    vImageMin_Planar8(&mid, &src, nil, 0, 0, kernel, kernel, vImage_Flags(kvImageNoFlags))
                }
            }
            closed[c] = small[c].map(Float.init)
        }

        // 3. 判断哪些位置是纸：不太暗，并且颜色接近整页的纸色（排除插图、照片、大色块）
        var luma = [Float](repeating: 0, count: count)
        var saturation = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let r = closed[0][i], g = closed[1][i], b = closed[2][i]
            luma[i] = 0.299 * r + 0.587 * g + 0.114 * b
            let hi = max(r, g, b), lo = min(r, g, b)
            saturation[i] = hi > 0 ? (hi - lo) / hi : 0
        }
        // 满版彩色图（封面、插画）：纸面估计里到处是色块之间的色度突变；真实书页的纸面估计只有少数阴影边
        let colorEdges = Self.colorEdgeDensity(closed, luma: luma, width: sw, height: sh)
        let paperLevel = Self.percentile(luma, 0.9)
        let brightSats = (0..<count).filter { luma[$0] >= paperLevel * 0.5 }.map { saturation[$0] }
        let paperSat = brightSats.isEmpty ? 0 : Self.percentile(brightSats.map { $0 * 255 }, 0.5) / 255
        var weights = [Float](repeating: 0, count: count)
        var paperCount = 0
        // 饱和度上限：台灯下偏暖的白纸约 0.22，录屏里偏粉的纸约 0.15；超过 0.40 的大片颜色是照片或色块，不是纸
        let saturationLimit = min(paperSat + 0.15, 0.40)
        let islands = darkIslands(luma, colors: closed, width: sw, height: sh)
        for i in 0..<count where luma[i] >= paperLevel * 0.15 && saturation[i] <= saturationLimit && !islands[i] {
            weights[i] = 1
            paperCount += 1
        }
        let fraction = Double(paperCount) / Double(count)

        let layout = protectPictures
            ? Self.pictureLayout(closed, unclosed: unclosed, luma: luma, paperLevel: paperLevel, richColorEdges: colorEdges > fullBleedEdgeDensity,
                                 width: sw, height: sh)
            : nil
        var fullBleed = protectPictures && (layout?.fullBleed == true || fraction < 0.15)
        let legacyGlobal = layout == nil && colorEdges > fullBleedEdgeDensity
        var picture: [Float] = []
        if let layout, !fullBleed {
            picture = layout.mask(width: sw, height: sh)
            var remaining = paperCount
            for i in 0..<count where picture[i] > 0 {
                if weights[i] > 0 { remaining -= 1 }
                weights[i] = 0
            }
            if remaining * 100 < count * 15 {
                fullBleed = true
                picture.removeAll()
            }
        }

        var planes = closed
        if fullBleed || fraction < 0.15 || legacyGlobal {
            // 几乎没有纸，或是满版彩色图：不去阴影，只按最亮部分做轻度白平衡
            for c in 0..<3 {
                let level = max(1, Self.percentile(closed[c], 0.98))
                planes[c] = [Float](repeating: level, count: count)
            }
        } else {
            // 4. 非纸区域的纸色用周围的纸插值补上（push-pull），这样插图不会被除成白色
            Self.pushPullFill(&planes, weights: weights, width: sw, height: sh)
        }
        // 增益上限
        for c in 0..<3 {
            let floor = 255 / maxGain
            for i in 0..<count where planes[c][i] < floor { planes[c][i] = floor }
        }
        if !picture.isEmpty {
            for i in 0..<count where picture[i] > 0 {
                // 画框的格子会跨过纸边。用插值后的纸色收紧遮罩，
                // 让同一格内的底纸仍走文字曲线，避免网格状白边或灰圈。
                var error: Float = 0
                for c in 0..<3 { error = max(error, abs(closed[c][i] / planes[c][i] - 1)) }
                picture[i] *= min(1, max(0, (error - 0.06) / 0.14))
            }
        }
        return PaperMap(width: sw, height: sh, factor: factor, planes: planes, paperFraction: fraction,
                        colorEdges: colorEdges, picture: picture, fullBleed: fullBleed)
    }

    private struct PictureLayout {
        let columns: Int
        let rows: Int
        let size: Int
        let marked: [Bool]
        let fullBleed: Bool

        func mask(width: Int, height: Int) -> [Float] {
            var result = [Float](repeating: 0, count: width * height)
            for y in 0..<height {
                let fy = max(0, min(Float(rows - 1), (Float(y) + 0.5) / Float(size) - 0.5))
                let y0 = Int(fy), y1 = min(rows - 1, y0 + 1), wy = fy - Float(y0)
                for x in 0..<width {
                    let fx = max(0, min(Float(columns - 1), (Float(x) + 0.5) / Float(size) - 0.5))
                    let x0 = Int(fx), x1 = min(columns - 1, x0 + 1), wx = fx - Float(x0)
                    let top = (marked[y0 * columns + x0] ? 1 - wx : 0) + (marked[y0 * columns + x1] ? wx : 0)
                    let bottom = (marked[y1 * columns + x0] ? 1 - wx : 0) + (marked[y1 * columns + x1] ? wx : 0)
                    result[y * width + x] = top + (bottom - top) * wy
                }
            }
            return result
        }
    }

    /// 在已经去掉细字的分析图上找局部画面。单条投影边或孤立印章不够，
    /// 需要邻接格子里的彩色纹理，或连续偏离亮纸参考色的区域。
    private static func pictureLayout(_ rgb: [[Float]], unclosed: [[UInt8]], luma: [Float],
                                      paperLevel: Float, richColorEdges: Bool, width: Int, height: Int) -> PictureLayout? {
        guard min(width, height) >= 24, paperLevel >= 16 else { return nil }
        let size = max(8, Int((Double(max(width, height)) / 36).rounded()))
        let columns = (width + size - 1) / size, rows = (height + size - 1) / size
        let count = columns * rows
        var reference = SIMD3<Float>.zero
        var referenceCount: Float = 0
        let step = max(1, size / 9)
        func chroma(_ i: Int) -> SIMD3<Float> {
            SIMD3(rgb[0][i], rgb[1][i], rgb[2][i]) / max(8, luma[i])
        }
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let i = y * width + x
                if luma[i] >= paperLevel {
                    reference += chroma(i)
                    referenceCount += 1
                }
            }
        }
        guard referenceCount > 0 else { return nil }
        reference /= referenceCount
        func difference(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
            let d = a - b
            return max(abs(d.x), abs(d.y), abs(d.z))
        }

        var seeds = [Bool](repeating: false, count: count)
        var canGrow = seeds
        var brightPaper = seeds
        var coloredTiles = 0, warmTiles = 0, coolTiles = 0
        var pastelTiles = SIMD4<Int32>.zero
        for gy in 0..<rows {
            for gx in 0..<columns {
                var samples = 0, offPaper = 0, bright = 0, warm = 0, cool = 0
                var colorJumps = 0, detailX = 0, detailY = 0, pastelInk = 0
                for y in stride(from: gy * size, to: min(height, (gy + 1) * size), by: step) {
                    for x in stride(from: gx * size, to: min(width, (gx + 1) * size), by: step) {
                        let i = y * width + x
                        let right = y * width + min(width - 1, x + step)
                        let down = min(height - 1, y + step) * width + x
                        let color = chroma(i)
                        let cast = difference(color, reference)
                        samples += 1
                        if color.x - color.z > 0.22 { warm += 1 }
                        if color.z - color.x > 0.22 { cool += 1 }
                        // 金棕色浅纹在去字时常跟着消失。只计中浅色且色度偏移明显的
                        // 原始前景。黑字与暖纸经过同一光照，其归一化色度接近。
                        let original = SIMD3(Float(unclosed[0][i]), Float(unclosed[1][i]), Float(unclosed[2][i]))
                        let originalLuma = original.x * 0.299 + original.y * 0.587 + original.z * 0.114
                        if originalLuma > luma[i] * 0.70 && originalLuma < luma[i] * 0.998 {
                            let offset = original / max(8, originalLuma) - color
                            if offset.x > 0.015 && offset.z < -0.035 { pastelInk += 1 }
                        }
                        if cast > 0.14 { offPaper += 1 }
                        if cast < 0.10 && luma[i] > paperLevel * 0.86 { bright += 1 }
                        if difference(color, chroma(right)) > 0.065 || difference(color, chroma(down)) > 0.065 {
                            colorJumps += 1
                        }
                        if abs(luma[right] - luma[i]) > 8 { detailX += 1 }
                        if abs(luma[down] - luma[i]) > 8 { detailY += 1 }
                    }
                }
                let t = gy * columns + gx
                let detail = min(detailX, detailY)
                let colored = offPaper * 100 >= samples * 57
                if colored { coloredTiles += 1 }
                if warm * 4 >= samples * 3 { warmTiles += 1 }
                if cool * 4 >= samples * 3 { coolTiles += 1 }
                let texture = colorJumps * 100 >= samples * 13
                    && (detail * 100 >= samples * 4 || colorJumps * 100 >= samples * 24)
                let printEdge = colored && colorJumps * 100 >= samples * 6
                    && detail * 100 >= samples * 2
                seeds[t] = texture || printEdge || (richColorEdges && colored)
                canGrow[t] = colored || detail * 100 >= samples * 8
                brightPaper[t] = bright * 100 >= samples * 80 && colorJumps * 100 < samples * 5
                if pastelInk * 100 >= samples * 8 {
                    pastelTiles[gx < columns / 2 ? 0 : 1] += 1
                    pastelTiles[gy < rows / 2 ? 2 : 3] += 1
                }
            }
        }

        // Require neighboring seeds. Flood through adjoining low-texture colored tiles,
        // so the flat sky in a photo is protected along with the textured foreground.
        func neighbors(_ i: Int) -> [Int] {
            let x = i % columns, y = i / columns
            var result: [Int] = []
            for yy in max(0, y - 1)...min(rows - 1, y + 1) {
                for xx in max(0, x - 1)...min(columns - 1, x + 1) where yy != y || xx != x {
                    result.append(yy * columns + xx)
                }
            }
            return result
        }
        var marked = [Bool](repeating: false, count: count)
        var queue: [Int] = []
        for i in 0..<count where seeds[i] && neighbors(i).filter({ seeds[$0] }).count >= 2 {
            marked[i] = true
            queue.append(i)
        }
        // 分散在大面积浅底上的印刷纹理（淡彩封面），避免用扫描白点抹掉它。
        if queue.count * 100 < count * 5,
           Int(pastelTiles[0] + pastelTiles[1]) * 100 >= count * 10,
           Int(pastelTiles.min()) * 100 >= count * 2 {
            return PictureLayout(columns: columns, rows: rows, size: size, marked: [], fullBleed: true)
        }
        let brightCount = brightPaper.count(where: { $0 })
        if brightCount * 100 < count * 16 && coloredTiles * 100 > count * 30
            && (queue.count >= 3 || min(warmTiles, coolTiles) * 100 >= count * 12) {
            return PictureLayout(columns: columns, rows: rows, size: size, marked: [], fullBleed: true)
        }
        guard queue.count >= 3 else { return nil }
        let seedCount = queue.count
        var next = 0
        while next < queue.count {
            let i = queue[next]
            next += 1
            for j in neighbors(i) where !marked[j] && (seeds[j] || canGrow[j]) {
                marked[j] = true
                queue.append(j)
            }
        }

        let paperCount = (0..<count).count { brightPaper[$0] && !marked[$0] }
        let fullBleed = paperCount * 100 < count * 19
            && (queue.count * 100 > count * 28 || seedCount * 100 > count * 9)
        return PictureLayout(columns: columns, rows: rows, size: size, marked: marked, fullBleed: fullBleed)
    }

    /// 满版彩色图的判定门槛：见 `colorEdgeDensity`。总装反例（录屏封面 01-review-01-cover）5.22，
    /// 录屏真实书页、合成书页、A4 和页内投影反例都 ≤ 0.45
    var fullBleedEdgeDensity = 2.0

    /// 纸面估计（闭运算后、去掉了文字）里色度突变（相邻像素各通道 ÷ 亮度之差的最大值 > 0.1）的像素比例 × 长边 / 512（%）。
    /// 乘长边是为了和分析分辨率无关：边是线，像素占比与边长成反比
    static func colorEdgeDensity(_ planes: [[Float]], luma: [Float], width: Int, height: Int) -> Double {
        guard width > 1, height > 1 else { return 0 }
        var edges = 0
        for y in 0..<(height - 1) {
            for x in 0..<(width - 1) {
                let i = y * width + x
                let l0 = max(8, luma[i]), lx = max(8, luma[i + 1]), ly = max(8, luma[i + width])
                var jump: Float = 0
                for c in 0..<3 {
                    let v = planes[c][i] / l0
                    jump = max(jump, abs(v - planes[c][i + 1] / lx), abs(v - planes[c][i + width] / ly))
                }
                if jump > 0.1 { edges += 1 }
            }
        }
        return Double(edges) / Double((width - 1) * (height - 1)) * 100 * Double(max(width, height)) / 512
    }

    /// 深色色块：比周围更大范围的纸明显暗（< 60%），整块不碰图像边缘，并且颜色和旁边的纸不一样。
    /// - 连到边缘的暗区是从画面外投进来的阴影（含书脊阴影），照常当纸去掉
    /// - 不碰边缘、但色度（各通道 ÷ 亮度）和紧邻的纸一致的暗区，是落在页内的投影（笔、手、尺子）：纸色只是变暗，仍当纸去掉
    ///   （总装反例 interior-96：页内 96 px 宽的软边投影曾被当成色块，彩色输出留下一条灰带、黑白变成黑带）
    /// - 剩下的才是色块、照片或粗黑框，不能当纸来除，否则会被提成浅色（总装反例 shadow-a4：阴影里的深青色块被洗成浅青）
    /// 已知局限：和纸同色相的中性深灰色块与页内投影分不开，按投影处理（会被提亮）。
    func darkIslands(_ luma: [Float], colors: [[Float]], width: Int, height: Int) -> [Bool] {
        let count = width * height
        // 大半径闭运算：抹掉比核小的深色块，得到「周围的纸」亮度；直线阴影边缘经闭运算位置不变
        let radius = max(2, Int((Double(max(width, height)) * islandRadiusFraction).rounded()))
        let kernel = vImagePixelCount(radius * 2 + 1)
        var source = luma.map { UInt8(max(0, min(255, $0))) }
        var surround = [UInt8](repeating: 0, count: count)
        var tmp = [UInt8](repeating: 0, count: count)
        source.withUnsafeMutableBytes { s in
            tmp.withUnsafeMutableBytes { t in
                surround.withUnsafeMutableBytes { o in
                    var src = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                    var mid = vImage_Buffer(data: t.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                    var out = vImage_Buffer(data: o.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                    vImageMax_Planar8(&src, &mid, nil, 0, 0, kernel, kernel, vImage_Flags(kvImageEdgeExtend))
                    vImageMin_Planar8(&mid, &out, nil, 0, 0, kernel, kernel, vImage_Flags(kvImageEdgeExtend))
                }
            }
        }
        var dark = [Bool](repeating: false, count: count)
        for i in 0..<count where luma[i] < Float(surround[i]) * 0.6 { dark[i] = true }
        // 从边缘出发把连到边缘的深色区域清掉，剩下的就是孤岛
        var stack: [Int] = []
        func push(_ i: Int) { if dark[i] { dark[i] = false; stack.append(i) } }
        for x in 0..<width { push(x); push((height - 1) * width + x) }
        for y in 0..<height { push(y * width); push(y * width + width - 1) }
        while let i = stack.popLast() {
            let x = i % width, y = i / width
            if x > 0 { push(i - 1) }
            if x < width - 1 { push(i + 1) }
            if y > 0 { push(i - width) }
            if y < height - 1 { push(i + width) }
        }
        clearShadowIslands(&dark, luma: luma, colors: colors, width: width, height: height)
        return dark
    }

    /// 页内投影和色块的分界：孤岛内部与周围一圈纸的色度差（各通道 ÷ 亮度，取最大的通道差）
    var islandChromaThreshold: Float = 0.12

    /// 混合光照（暖光下的纸、冷色天光里的影子）时投影的色度会偏开纸面，靠色度分不开投影和色块。这时看边缘：
    /// 投影有半影，从纸到影子是一段宽的渐变；印刷的色块边缘是硬的。色度差在 `islandChromaThreshold` 到这个值之间、
    /// 而边缘过渡宽度 ≥ 长边 × `islandSoftEdgeFraction` 的孤岛也按投影处理。
    /// 总装反例 shadow-blue-16（纸 250,248,242 → 影 110,109,126）：色度差 0.124，过渡 5.6 px（长边 0.70%）；
    /// 混合冷光 0.186；色块（深青 0.32、深棕 0.46）过渡 1.0 px（0.12%）。上限 0.24 给软边彩色插图留余地。
    var islandSoftChromaThreshold: Float = 0.24
    var islandSoftEdgeFraction: Float = 0.004

    /// 孤岛边缘的平均过渡宽度（像素）：岛外扩 3 圈范围内、亮度介于岛心（第 10 百分位）和外圈纸之间（两头各留 10%）的
    /// 像素数 ÷ 岛的边界长度。硬边约 1，软边约等于半影宽度
    func softEdgeWidth(_ members: [Int], label: [Int32], luma: [Float], dark: [Bool], box: (Int, Int, Int, Int),
                       ring: Int, width: Int, height: Int) -> Float {
        let (minX, maxX, minY, maxY) = box
        var core = members.map { luma[$0] }
        core.sort()
        let coreLevel = core[core.count / 10]
        var boundary = 0
        for i in members {
            let x = i % width, y = i / width
            if x == 0 || x == width - 1 || y == 0 || y == height - 1
                || !dark[i - 1] || !dark[i + 1] || !dark[i - width] || !dark[i + width] { boundary += 1 }
        }
        var paper: Float = 0, paperCount: Float = 0
        for y in max(0, minY - ring)...min(height - 1, maxY + ring) {
            for x in max(0, minX - ring)...min(width - 1, maxX + ring) {
                let i = y * width + x
                guard !dark[i], label[i] < 0 else { continue }
                paper += luma[i]
                paperCount += 1
            }
        }
        guard paperCount > 0, boundary > 0 else { return 0 }
        paper /= paperCount
        let delta = paper - coreLevel
        guard delta > 0 else { return 0 }
        let low = coreLevel + 0.1 * delta, high = paper - 0.1 * delta
        let reach = ring * 3
        var transition = 0
        for y in max(0, minY - reach)...min(height - 1, maxY + reach) {
            for x in max(0, minX - reach)...min(width - 1, maxX + reach) {
                let v = luma[y * width + x]
                if v > low && v < high { transition += 1 }
            }
        }
        return Float(transition) / Float(boundary)
    }

    /// 把色度和紧邻纸面一致的孤岛（页内投影）从孤岛里去掉
    func clearShadowIslands(_ dark: inout [Bool], luma: [Float], colors: [[Float]], width: Int, height: Int) {
        let count = width * height
        var label = [Int32](repeating: -1, count: count)
        let ring = max(2, Int((Double(max(width, height)) * 0.01).rounded()))
        var stack: [Int] = []
        var next: Int32 = 0
        for start in 0..<count where dark[start] && label[start] < 0 {
            // 连通块
            var members: [Int] = []
            var minX = width, maxX = 0, minY = height, maxY = 0
            label[start] = next
            stack.append(start)
            while let i = stack.popLast() {
                members.append(i)
                let x = i % width, y = i / width
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for j in [x > 0 ? i - 1 : -1, x < width - 1 ? i + 1 : -1, y > 0 ? i - width : -1, y < height - 1 ? i + width : -1]
                where j >= 0 && dark[j] && label[j] < 0 {
                    label[j] = next
                    stack.append(j)
                }
            }
            // 孤岛内部和外圈纸（外扩 ring 范围内、不是暗区的像素）的平均色度
            func chroma(_ i: Int) -> (Float, Float, Float) {
                let l = max(8, luma[i])
                return (colors[0][i] / l, colors[1][i] / l, colors[2][i] / l)
            }
            var inside: (Float, Float, Float) = (0, 0, 0)
            for i in members { let c = chroma(i); inside.0 += c.0; inside.1 += c.1; inside.2 += c.2 }
            let n = Float(members.count)
            inside = (inside.0 / n, inside.1 / n, inside.2 / n)
            var outside: (Float, Float, Float) = (0, 0, 0)
            var m: Float = 0
            for y in max(0, minY - ring)...min(height - 1, maxY + ring) {
                for x in max(0, minX - ring)...min(width - 1, maxX + ring) {
                    let i = y * width + x
                    guard !dark[i], label[i] < 0 else { continue }
                    let c = chroma(i); outside.0 += c.0; outside.1 += c.1; outside.2 += c.2; m += 1
                }
            }
            if m > 0 {
                outside = (outside.0 / m, outside.1 / m, outside.2 / m)
                let difference = max(abs(inside.0 - outside.0), abs(inside.1 - outside.1), abs(inside.2 - outside.2))
                let isShadow = difference < islandChromaThreshold
                    || (difference < islandSoftChromaThreshold
                        && softEdgeWidth(members, label: label, luma: luma, dark: dark, box: (minX, maxX, minY, maxY),
                                         ring: ring, width: width, height: height)
                            >= islandSoftEdgeFraction * Float(max(width, height)))
                if isShadow { for i in members { dark[i] = false } }
            }
            next += 1
        }
    }

    /// 0...255 范围内数值的分位数（按整数直方图，精度 1）。
    static func percentile(_ values: [Float], _ q: Double) -> Float {
        guard !values.isEmpty else { return 0 }
        var histogram = [Int](repeating: 0, count: 256)
        for v in values { histogram[Int(max(0, min(255, v)))] += 1 }
        let target = Int(Double(values.count - 1) * q)
        var seen = 0
        for (level, n) in histogram.enumerated() {
            seen += n
            if seen > target { return Float(level) }
        }
        return 255
    }

    /// 带权重的金字塔填补：权重为 0 的位置用更粗一层的双线性插值补上。
    static func pushPullFill(_ planes: inout [[Float]], weights: [Float], width: Int, height: Int) {
        guard weights.contains(where: { $0 < 1 }) else { return }
        guard width > 1 || height > 1 else { return }
        let cw = (width + 1) / 2
        let ch = (height + 1) / 2
        var coarse = [[Float]](repeating: [Float](repeating: 0, count: cw * ch), count: planes.count)
        var coarseWeights = [Float](repeating: 0, count: cw * ch)
        for cy in 0..<ch {
            for cx in 0..<cw {
                var wsum: Float = 0
                var vsum = [Float](repeating: 0, count: planes.count)
                for y in (cy * 2)..<min(height, cy * 2 + 2) {
                    for x in (cx * 2)..<min(width, cx * 2 + 2) {
                        let w = weights[y * width + x]
                        guard w > 0 else { continue }
                        wsum += w
                        for c in 0..<planes.count { vsum[c] += planes[c][y * width + x] * w }
                    }
                }
                let i = cy * cw + cx
                coarseWeights[i] = min(1, wsum)
                if wsum > 0 { for c in 0..<planes.count { coarse[c][i] = vsum[c] / wsum } }
            }
        }
        pushPullFill(&coarse, weights: coarseWeights, width: cw, height: ch)
        for y in 0..<height {
            let fy = max(0, min(Float(ch - 1), (Float(y) + 0.5) / 2 - 0.5))
            let y0 = Int(fy), y1 = min(ch - 1, y0 + 1), wy = fy - Float(y0)
            for x in 0..<width {
                let i = y * width + x
                let w = weights[i]
                guard w < 1 else { continue }
                let fx = max(0, min(Float(cw - 1), (Float(x) + 0.5) / 2 - 0.5))
                let x0 = Int(fx), x1 = min(cw - 1, x0 + 1), wx = fx - Float(x0)
                for c in 0..<planes.count {
                    let p = coarse[c]
                    let top = p[y0 * cw + x0] + (p[y0 * cw + x1] - p[y0 * cw + x0]) * wx
                    let bottom = p[y1 * cw + x0] + (p[y1 * cw + x1] - p[y1 * cw + x0]) * wx
                    let up = top + (bottom - top) * wy
                    planes[c][i] = planes[c][i] * w + up * (1 - w)
                }
            }
        }
    }

    // MARK: - 7.2–7.4 背景除法、曲线、按模式输出

    /// 比值（像素 ÷ 纸色）的量化精度：比值 × 256，最大 4 倍。
    static let ratioScale: Float = 256
    static let lutSize = 1024

    static func toneCurve(blackPoint: Float, whitePoint: Float, gamma: Float) -> [UInt8] {
        (0..<lutSize).map { i in
            let ratio = Float(i) / ratioScale
            let t = max(0, min(1, (ratio - blackPoint) / (whitePoint - blackPoint)))
            return UInt8((pow(t, gamma) * 255).rounded())
        }
    }

    static let colorCurve = toneCurve(blackPoint: 0.20, whitePoint: 0.86, gamma: 1.0)
    static let grayCurve = toneCurve(blackPoint: 0.20, whitePoint: 0.86, gamma: 1.0)
    /// 黑白：纸和笔画都是纯色，比值 0.40–0.85 之间是很陡的平滑过渡，再做 2×2 超采样（见 supersampleBlackWhite）。
    /// 不超采样时，硬阈值（0.977）和这条曲线（0.989）都会让 OCR 少认字：小号中文丢笔画、小写 k 被认成 K。
    /// 更陡的 0.50–0.70 合成样本也能达标，但真实录屏帧里笔画变细、句号问号消失，不用。
    static let blackWhiteCurve: [UInt8] = (0..<lutSize).map { i in
        let t = max(0, min(1, (Float(i) / ratioScale - 0.40) / 0.45))
        return UInt8((t * t * (3 - 2 * t) * 255).rounded())
    }

    /// 限制亮部增益，校正后白端仍逐渐收敛到 255，保留高光层次。
    private static func pictureTone(_ value: UInt8, gain: Float) -> Float {
        let v = Float(value)
        return v + v * (gain - 1) * (1 - v / 255)
    }

    private func normalizeFullBleed(_ pixels: UnsafeMutablePointer<UInt8>, count: Int, paper: PaperMap) {
        // 通道高分位只给温和的色偏参考，避免让天空或封面底色充当白色。
        let white = paper.planes.map { $0[0] }
        let brightest = white.max() ?? 255
        let exposure = min(1.16, 255 / brightest)
        let curves = white.map { level in
            let gain = exposure * min(1.12, 1 + 0.30 * (brightest / level - 1))
            return (0...255).map { i -> UInt8 in
                let v = Self.pictureTone(UInt8(i), gain: gain)
                let t = Float(i) / 255
                let contrast = 8 * t * (1 - t) * (2 * t - 1)
                return UInt8(clamping: Int((v + contrast).rounded()))
            }
        }
        for i in 0..<count {
            let p = pixels + i * 4
            p[0] = curves[0][Int(p[0])]
            p[1] = curves[1][Int(p[1])]
            p[2] = curves[2][Int(p[2])]
        }
    }

    func normalize(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int,
                   paper: PaperMap, mode: ScanLookMode) {
        if paper.fullBleed {
            normalizeFullBleed(pixels, count: width * height, paper: paper)
            return
        }
        let sw = paper.width, sh = paper.height
        let scale = Float(paper.factor)
        // 横向插值表
        var x0s = [Int](repeating: 0, count: width)
        var x1s = [Int](repeating: 0, count: width)
        var wxs = [Float](repeating: 0, count: width)
        for x in 0..<width {
            let fx = max(0, min(Float(sw - 1), (Float(x) + 0.5) / scale - 0.5))
            x0s[x] = Int(fx); x1s[x] = min(sw - 1, Int(fx) + 1); wxs[x] = fx - Float(Int(fx))
        }
        let curve: [UInt8] = switch mode {
        case .color: Self.colorCurve
        case .grayscale: Self.grayCurve
        case .blackWhite: Self.blackWhiteCurve
        }
        let maxIndex = Self.lutSize - 1
        // 每一行：先在纸色图上纵向插值出一行「256 ÷ 纸色」，再逐像素横向插值
        var recip = [[Float]](repeating: [Float](repeating: 0, count: sw), count: 3)
        var cachedRow = -1
        let protectsPictures = !paper.picture.isEmpty
        var pictureRow = [Float](repeating: 0, count: sw)
        let supersample = mode == .blackWhite
        var grayIndex = supersample ? [UInt16](repeating: 0, count: width * height) : []
        grayIndex.withUnsafeMutableBufferPointer { grayIndex in
        curve.withUnsafeBufferPointer { lut in
            for y in 0..<height {
                let fy = max(0, min(Float(sh - 1), (Float(y) + 0.5) / scale - 0.5))
                let y0 = Int(fy), y1 = min(sh - 1, y0 + 1), wy = fy - Float(y0)
                let rowKey = y0 * 4096 + Int(wy * 4095)
                if rowKey != cachedRow {
                    cachedRow = rowKey
                    if protectsPictures {
                        for sx in 0..<sw {
                            let a = paper.picture[y0 * sw + sx], b = paper.picture[y1 * sw + sx]
                            pictureRow[sx] = a + (b - a) * wy
                        }
                    }
                    for c in 0..<3 {
                        let p = paper.planes[c]
                        for sx in 0..<sw {
                            let v = p[y0 * sw + sx] + (p[y1 * sw + sx] - p[y0 * sw + sx]) * wy
                            recip[c][sx] = Self.ratioScale / v
                        }
                    }
                }
                let row = pixels + y * width * 4
                recip[0].withUnsafeBufferPointer { rr in
                    recip[1].withUnsafeBufferPointer { rg in
                        recip[2].withUnsafeBufferPointer { rb in
                            for x in 0..<width {
                                let a = x0s[x], b = x1s[x], w = wxs[x]
                                let kr = rr[a] + (rr[b] - rr[a]) * w
                                let kg = rg[a] + (rg[b] - rg[a]) * w
                                let kb = rb[a] + (rb[b] - rb[a]) * w
                                let p = row + x * 4
                                let ir = min(maxIndex, Int(Float(p[0]) * kr))
                                let ig = min(maxIndex, Int(Float(p[1]) * kg))
                                let ib = min(maxIndex, Int(Float(p[2]) * kb))
                                switch mode {
                                case .color:
                                    if protectsPictures {
                                        let amount = pictureRow[a] + (pictureRow[b] - pictureRow[a]) * w
                                        if amount > 0 {
                                            p[0] = Self.blendPicture(p[0], paperValue: lut[ir], gain: kr, amount: amount)
                                            p[1] = Self.blendPicture(p[1], paperValue: lut[ig], gain: kg, amount: amount)
                                            p[2] = Self.blendPicture(p[2], paperValue: lut[ib], gain: kb, amount: amount)
                                            continue
                                        }
                                    }
                                    p[0] = lut[ir]; p[1] = lut[ig]; p[2] = lut[ib]
                                case .grayscale, .blackWhite:
                                    let gi = (77 * ir + 150 * ig + 29 * ib) >> 8
                                    // 黑白：只记比值，像素由超采样一次写出
                                    if supersample { grayIndex[y * width + x] = UInt16(gi); continue }
                                    let v = lut[gi]
                                    p[0] = v; p[1] = v; p[2] = v
                                }
                            }
                        }
                    }
                }
            }
        }
        }
        if supersample {
            supersampleBlackWhite(pixels, grayIndex, width: width, height: height, curve: curve)
        }
    }

    private static func blendPicture(_ value: UInt8, paperValue: UInt8, gain: Float, amount: Float) -> UInt8 {
        let corrected = pictureTone(value, gain: min(1.85, gain * (255 / ratioScale)))
        return UInt8(clamping: Int((Float(paperValue) + amount * (corrected - Float(paperValue))).rounded()))
    }

    /// 黑白 2×2 超采样：在像素中心 ±¼ 像素处双线性插值比值，各自过曲线再平均。
    /// 相当于在 2 倍分辨率上二值化再缩回原尺寸，笔画边缘得到亚像素精度的灰边，小号中文和小写字母的形状不被切坏。
    func supersampleBlackWhite(_ pixels: UnsafeMutablePointer<UInt8>, _ g: [UInt16], width: Int, height: Int,
                               curve: [UInt8]) {
        let maxIndex = curve.count - 1
        // 曲线单调：≥ white 的比值一定是纯白，≤ black 的一定是纯黑。4 个子采样都是周围 3×3 的加权平均，
        // 所以 3×3 全部在同一侧时结果和逐个子采样完全一样，直接写结果（纸面和笔画内部占绝大多数像素）
        let lastNonWhite: Int? = (0...maxIndex).last { curve[$0] < 255 }
        let white: Int = lastNonWhite.map { $0 + 1 } ?? 0  // 可能是 maxIndex + 1：没有纯白段
        let black = (0...maxIndex).first { curve[$0] > 0 }.map { $0 - 1 } ?? maxIndex    // 可能是 -1：没有纯黑段
        g.withUnsafeBufferPointer { g in
            curve.withUnsafeBufferPointer { lut in
                var columnMin = [UInt16](repeating: 0, count: width)
                var columnMax = [UInt16](repeating: 0, count: width)
                for y in 0..<height {
                    let up = max(0, y - 1) * width, mid = y * width, down = min(height - 1, y + 1) * width
                    // 先求每列上中下三行的最小、最大值，再在横向取 3 列
                    for x in 0..<width {
                        let a = g[up + x], b = g[mid + x], c = g[down + x]
                        columnMin[x] = min(min(a, b), c)
                        columnMax[x] = max(max(a, b), c)
                    }
                    for x in 0..<width {
                        let l = max(0, x - 1), r = min(width - 1, x + 1)
                        let lo = min(min(columnMin[l], columnMin[x]), columnMin[r])
                        if Int(lo) >= white {
                            let p = pixels + (mid + x) * 4
                            p[0] = 255; p[1] = 255; p[2] = 255
                            continue
                        }
                        let hi = max(max(columnMax[l], columnMax[x]), columnMax[r])
                        if Int(hi) <= black {
                            let p = pixels + (mid + x) * 4
                            p[0] = 0; p[1] = 0; p[2] = 0
                            continue
                        }
                        // 先纵向：上半、下半两个子行（各 ¾ 本行 + ¼ 相邻行）
                        let tl = 0.75 * Float(g[mid + l]) + 0.25 * Float(g[up + l])
                        let tc = 0.75 * Float(g[mid + x]) + 0.25 * Float(g[up + x])
                        let tr = 0.75 * Float(g[mid + r]) + 0.25 * Float(g[up + r])
                        let bl = 0.75 * Float(g[mid + l]) + 0.25 * Float(g[down + l])
                        let bc = 0.75 * Float(g[mid + x]) + 0.25 * Float(g[down + x])
                        let br = 0.75 * Float(g[mid + r]) + 0.25 * Float(g[down + r])
                        // 再横向：左、右两个子列
                        let s0 = Int(lut[min(maxIndex, Int(0.75 * tc + 0.25 * tl + 0.5))])
                        let s1 = Int(lut[min(maxIndex, Int(0.75 * tc + 0.25 * tr + 0.5))])
                        let s2 = Int(lut[min(maxIndex, Int(0.75 * bc + 0.25 * bl + 0.5))])
                        let s3 = Int(lut[min(maxIndex, Int(0.75 * bc + 0.25 * br + 0.5))])
                        let v = UInt8((s0 + s1 + s2 + s3 + 2) >> 2)
                        let p = pixels + (mid + x) * 4
                        p[0] = v; p[1] = v; p[2] = v
                    }
                }
            }
        }
    }
}
