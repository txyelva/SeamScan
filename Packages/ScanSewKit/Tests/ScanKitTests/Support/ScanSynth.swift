import Accelerate
import CoreGraphics
import CoreText
import Foundation
@testable import ScanKit

/// RGBA8 像素缓冲（行从上到下）。
struct RGBAImage {
    var width: Int
    var height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width; self.height = height; self.pixels = pixels
    }

    init(_ image: CGImage) {
        width = image.width; height = image.height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        let (w, h) = (width, height)
        pixels.withUnsafeMutableBytes { bytes in
            let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    func makeImage() -> CGImage {
        let data = CFDataCreate(nil, pixels, pixels.count)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    func rgb(_ i: Int) -> (Double, Double, Double) {
        (Double(pixels[i * 4]), Double(pixels[i * 4 + 1]), Double(pixels[i * 4 + 2]))
    }

    func luma(_ i: Int) -> Double {
        let (r, g, b) = rgb(i)
        return 0.299 * r + 0.587 * g + 0.114 * b
    }
}

/// 合成的「拍出来的文字页」：干净页面 + 光照退化，附带真值掩码（M6-1 验收用）。
struct SynthPage {
    enum Degradation: String, CaseIterable, Sendable {
        case clean, shadow, warm, gradient, combined
    }

    static let truthLines = [
        "黑暗中，母亲拭去青春期孩子脸上的泪。",
        "似乎我心中最柔软的一块，被莫名击中了。",
        "于是古人的一句话，再次在我脑海中响起。",
        "Scan the page and keep every word clear.",
        "文字缘深于骨肉情，或者说骨肉情更甚。",
        "阴影里的字也要和亮处一样清楚可读。",
        "ScanSew 2026 makes paper look scanned.",
        "上海市中学生年度最佳作文选，二〇二五。",
    ]

    let width: Int
    let height: Int
    /// 退化后的照片
    let photo: RGBAImage
    /// 没有退化的原页面
    let clean: RGBAImage
    /// 文字核心像素（只画文字时亮度 < 60）
    let ink: [Bool]
    /// 纸面像素：附近 4 像素内没有文字，并且不在印章、插图里
    let paper: [Bool]
    /// 每个像素的光照系数（只含阴影部分，0.45...1）
    let shadowFactor: [Float]
    /// 印章圆心和半径
    let stamp: (x: Int, y: Int, r: Int)
    /// 预先算好的下标，指标只遍历这些像素
    let inkIndices: [Int]
    let paperIndices: [Int]

    /// 同一种退化只生成一次（1000×1400，各测试共用）
    nonisolated(unsafe) private static var cache: [Degradation: SynthPage] = [:]
    private static let lock = NSLock()
    static func shared(_ degradation: Degradation) -> SynthPage {
        lock.lock(); defer { lock.unlock() }
        if let page = cache[degradation] { return page }
        let page = SynthPage(degradation: degradation)
        cache[degradation] = page
        return page
    }

    var truthText: String { Self.truthLines.joined() }

    init(width: Int = 1000, height: Int = 1400, degradation: Degradation, fontSize: CGFloat = 30) {
        self.width = width
        self.height = height
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let scale = CGFloat(width) / 1000
        let stamp = (x: Int(800 * scale), y: Int(1180 * scale), r: Int(70 * scale))
        self.stamp = stamp

        func render(textOnly: Bool) -> RGBAImage {
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            buffer.withUnsafeMutableBytes { bytes in
                let ctx = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                // CG 坐标原点在左下；下面统一按「从上往下」的 y 换算
                ctx.setFillColor(CGColor(srgbRed: textOnly ? 1 : 0.97, green: textOnly ? 1 : 0.97, blue: textOnly ? 1 : 0.96, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                let font = CTFontCreateWithName("PingFang SC" as CFString, fontSize * scale, nil)
                let ink = CGColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1)
                for (i, line) in Self.truthLines.enumerated() {
                    let attributed = NSAttributedString(string: line, attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String): font,
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
                    ])
                    let ctLine = CTLineCreateWithAttributedString(attributed)
                    let top = (110 + CGFloat(i) * 105) * scale
                    ctx.textPosition = CGPoint(x: 80 * scale, y: CGFloat(height) - top)
                    CTLineDraw(ctLine, ctx)
                }
                guard !textOnly else { return }
                // 彩色插图（橙 + 蓝）
                ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.55, blue: 0.15, alpha: 1))
                ctx.fill(CGRect(x: 80 * scale, y: CGFloat(height) - 1300 * scale, width: 220 * scale, height: 200 * scale))
                ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.40, blue: 0.80, alpha: 1))
                ctx.fill(CGRect(x: 300 * scale, y: CGFloat(height) - 1300 * scale, width: 220 * scale, height: 200 * scale))
                // 红色印章
                ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.12, blue: 0.12, alpha: 1))
                ctx.fillEllipse(in: CGRect(x: CGFloat(stamp.x - stamp.r), y: CGFloat(height - stamp.y - stamp.r),
                                           width: CGFloat(stamp.r * 2), height: CGFloat(stamp.r * 2)))
            }
            return RGBAImage(width: width, height: height, pixels: buffer)
        }

        let page = render(textOnly: false)
        let text = render(textOnly: true)
        clean = page

        // 文字层的亮度：ink = 核心笔画；用最小值滤波（9×9）找出「4 像素内没有文字」的纸面
        var textLuma = [UInt8](repeating: 255, count: width * height)
        for i in 0..<(width * height) { textLuma[i] = UInt8(text.luma(i).rounded()) }
        var nearInk = [UInt8](repeating: 255, count: width * height)
        textLuma.withUnsafeMutableBytes { src in
            nearInk.withUnsafeMutableBytes { dst in
                var s = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var d = vImage_Buffer(data: dst.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                vImageMin_Planar8(&s, &d, nil, 0, 0, 9, 9, vImage_Flags(kvImageNoFlags))
            }
        }
        var ink = [Bool](repeating: false, count: width * height)
        var paper = [Bool](repeating: false, count: width * height)
        let illustration = (x0: Int(74 * scale), x1: Int(526 * scale), y0: Int(1094 * scale), y1: Int(1306 * scale))
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                ink[i] = textLuma[i] < 60
                guard nearInk[i] >= 250 else { continue }
                if x >= illustration.x0, x < illustration.x1, y >= illustration.y0, y < illustration.y1 { continue }
                let dx = x - stamp.x, dy = y - stamp.y
                if dx * dx + dy * dy <= (stamp.r + 6) * (stamp.r + 6) { continue }
                paper[i] = true
            }
        }
        self.ink = ink
        self.paper = paper
        inkIndices = (0..<(width * height)).filter { ink[$0] }
        // 纸面统计每隔 5 个像素取 1 个，足够稳定，调试构建下也快
        paperIndices = stride(from: 0, to: width * height, by: 5).filter { paper[$0] }

        // 光照
        let hasShadow = degradation == .shadow || degradation == .combined
        let hasGradient = degradation == .gradient || degradation == .combined
        let hasWarm = degradation == .warm || degradation == .combined
        let cast: (Float, Float, Float) = hasWarm ? (1.0, 0.88, 0.78) : (1, 1, 1)
        var shadowFactor = [Float](repeating: 1, count: width * height)
        var out = page.pixels
        let source = page.pixels
        var seed: UInt32 = 12345
        let penumbra = Float(12) * Float(scale)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                var light: Float = 1
                if hasShadow {
                    // 右下方一道斜向阴影，覆盖下半部的文字、插图和印章
                    let d = (Float(x) + Float(y) - Float(width + height) * 0.45) / 1.4142
                    let t = max(0, min(1, (d + penumbra) / (2 * penumbra)))
                    let s = 1 - 0.55 * t * t * (3 - 2 * t)
                    shadowFactor[i] = s
                    light *= s
                }
                if hasGradient { light *= 0.55 + 0.45 * Float(x) / Float(width - 1) }
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Float(Int(seed >> 29)) - 3.5   // -3.5...3.5
                let r = Float(source[i * 4]) * light * cast.0 + noise
                let g = Float(source[i * 4 + 1]) * light * cast.1 + noise
                let b = Float(source[i * 4 + 2]) * light * cast.2 + noise
                out[i * 4] = UInt8(max(0, min(255, r.rounded())))
                out[i * 4 + 1] = UInt8(max(0, min(255, g.rounded())))
                out[i * 4 + 2] = UInt8(max(0, min(255, b.rounded())))
            }
        }
        self.shadowFactor = shadowFactor
        photo = RGBAImage(width: width, height: height, pixels: out)
    }
}

/// M6 统一指标（roadmap M6 开头的定义）。
enum ScanMetrics {
    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    /// 纸面亮度标准差
    static func paperStd(_ image: RGBAImage, _ page: SynthPage) -> Double {
        var sum = 0.0, sq = 0.0, n = 0.0
        for i in page.paperIndices {
            let l = image.luma(i); sum += l; sq += l * l; n += 1
        }
        let mean = sum / n
        return (sq / n - mean * mean).squareRoot()
    }

    enum Region { case lit, shadow }

    /// 区域内纸面亮度中位数 − 文字亮度中位数
    static func textContrast(_ image: RGBAImage, _ page: SynthPage, region: Region) -> Double {
        func inRegion(_ i: Int) -> Bool {
            let s = page.shadowFactor[i]
            return region == .lit ? s > 0.98 : s < 0.5
        }
        let inkValues = page.inkIndices.filter(inRegion).map { image.luma($0) }
        let paperValues = page.paperIndices.filter(inRegion).map { image.luma($0) }
        return median(paperValues) - median(inkValues)
    }

    /// 纸面 RGB 三通道均值的最大差
    static func paperCast(_ image: RGBAImage, _ page: SynthPage) -> Double {
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for i in page.paperIndices {
            let p = image.rgb(i); r += p.0; g += p.1; b += p.2; n += 1
        }
        let means = [r / n, g / n, b / n]
        return means.max()! - means.min()!
    }

    /// 印章内部平均颜色的色相（度）和饱和度
    static func stampHueSaturation(_ image: RGBAImage, _ page: SynthPage) -> (hue: Double, saturation: Double) {
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        let inner = Int(Double(page.stamp.r) * 0.7)
        for y in (page.stamp.y - inner)...(page.stamp.y + inner) {
            for x in (page.stamp.x - inner)...(page.stamp.x + inner) {
                let dx = x - page.stamp.x, dy = y - page.stamp.y
                guard dx * dx + dy * dy <= inner * inner else { continue }
                let p = image.rgb(y * image.width + x); r += p.0; g += p.1; b += p.2; n += 1
            }
        }
        return hueSaturation(r / n, g / n, b / n)
    }

    static func hueSaturation(_ r: Double, _ g: Double, _ b: Double) -> (hue: Double, saturation: Double) {
        let hi = max(r, g, b), lo = min(r, g, b), delta = hi - lo
        guard delta > 0 else { return (0, 0) }
        var hue: Double
        if hi == r { hue = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
        else if hi == g { hue = 60 * ((b - r) / delta + 2) }
        else { hue = 60 * ((r - g) / delta + 4) }
        if hue < 0 { hue += 360 }
        return (hue, delta / hi)
    }

    /// 黑白模式：阴影区纸面被判成黑的比例
    static func blackPaperInShadow(_ image: RGBAImage, _ page: SynthPage) -> Double {
        var black = 0.0, n = 0.0
        for i in page.paperIndices where page.shadowFactor[i] < 0.5 {
            n += 1; if image.luma(i) < 128 { black += 1 }
        }
        return n > 0 ? black / n : 0
    }

    /// 黑白模式：文字核心像素保持为黑的比例
    static func inkRecall(_ image: RGBAImage, _ page: SynthPage) -> Double {
        var hit = 0.0, n = 0.0
        for i in page.inkIndices {
            n += 1; if image.luma(i) < 128 { hit += 1 }
        }
        return hit / n
    }

    /// 字符级 OCR 准确率：1 − 编辑距离 ÷ 真值长度（忽略空白）
    static func ocrAccuracy(_ image: CGImage, truth: String,
                            capture: (RecognizedText) -> Void = { _ in }) async throws -> Double {
        // 本机负载高时 Vision 偶尔直接报错（recognitionFailed，不是认错字）：最多重试 2 次，准确率断言不变
        var attempt = 0
        var recognized: RecognizedText?
        while recognized == nil {
            do { recognized = try await VisionTextRecognizer().recognize(image) } catch ScanError.recognitionFailed where attempt < 2 {
                attempt += 1
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        // 诊断必须使用本次评分的识别结果，不能再请求一次 Vision。
        capture(recognized!)
        let text = recognized!.plainText
        let a = Array(text.filter { !$0.isWhitespace }), b = Array(truth.filter { !$0.isWhitespace })
        var previous = Array(0...b.count)
        for i in 1...max(1, a.count) where !a.isEmpty {
            var current = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        let distance = a.isEmpty ? b.count : previous[b.count]
        return max(0, 1 - Double(distance) / Double(b.count))
    }
}
