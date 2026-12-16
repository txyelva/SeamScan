import CoreGraphics
import Foundation

/// 书籍模式（M6-3）：一张跨页照片 → 找中缝 → 拆成左右两页（architecture.md §7.5）。
///
/// 中缝 = 横向 30%–70% 里「纸面最暗（书脊阴影）、附近没有文字」的列，并且两侧都更亮、都有文字。
/// 没有明显的书脊阴影或一侧没有文字（单页、封面、双栏排版的单页）时置信度低，不拆。
/// 拆开后由调用方对每页分别做 `ScanLook`（光照估计按页进行，中缝阴影在那一步去掉）。
public struct BookSpread: Sendable {
    /// 拆页结果。坐标是原图像素（左上角为原点）。
    public struct Detection: Sendable, Equatable {
        /// 中缝所在的列
        public var gutterX: Int
        /// 0...1，≥ `minimumConfidence` 才拆
        public var confidence: Double
        /// 左页、右页的裁切区域（自动拆页去掉中缝两侧的暗边；手动拆分不裁，两页拼起来就是原图）
        public var left: CGRect
        public var right: CGRect
    }

    /// 分析时把图缩到宽度不超过这个值（整数倍缩小）
    public var analysisWidth = 1024
    /// 中缝的搜索范围（占画面宽度）
    public var searchRange: ClosedRange<Double> = 0.30...0.70
    /// 置信度门槛
    public var minimumConfidence = 0.5
    /// 自动拆页时中缝两侧各裁掉的宽度（占单页宽度）：纸面在中缝处弯折，最靠里的一条总是暗的。手动拆分不裁
    public var gutterTrimFraction = 0.015

    public init() {}

    /// 找中缝。图太小或找不到时返回 nil；置信度低也会返回结果（`shouldSplit` 为 false）。
    public func detect(_ image: CGImage) -> Detection? {
        guard let plane = Self.lumaPlane(image, maxWidth: analysisWidth) else { return nil }
        guard let found = findGutter(plane) else { return nil }
        let factor = Double(image.width) / Double(plane.width)
        let gutter = Int(((Double(found.column) + 0.5) * factor).rounded())
        return detection(width: image.width, height: image.height, gutterX: gutter, confidence: found.confidence)
    }

    /// 按给定中缝算左右裁切区域。`trimsGutter` 为 true（自动拆页）时中缝两侧各裁掉单页宽度的 `gutterTrimFraction`，
    /// false（手动拆分）时一个像素都不裁：左页到中缝为止，右页从中缝开始
    func detection(width: Int, height: Int, gutterX: Int, confidence: Double, trimsGutter: Bool = true) -> Detection {
        let gutter = min(max(gutterX, 2), width - 2)
        let pageWidth = Double(min(gutter, width - gutter))
        let trim = trimsGutter ? min(gutter - 1, width - gutter - 1, max(1, Int((pageWidth * gutterTrimFraction).rounded()))) : 0
        let h = CGFloat(height)
        return Detection(
            gutterX: gutter,
            confidence: confidence,
            left: CGRect(x: 0, y: 0, width: CGFloat(max(1, gutter - trim)), height: h),
            right: CGRect(x: CGFloat(gutter + trim), y: 0, width: CGFloat(max(1, width - gutter - trim)), height: h)
        )
    }

    /// 手动拆分：不看置信度，总是拆成两页，中缝两侧不裁，两页宽度加起来等于原图。
    /// - Parameter gutterX: 用户指定的中缝列（原图像素）；nil = 用 `detect` 的最佳候选，连候选都没有时取画面正中。
    ///   返回的 `confidence` 是自动检测的置信度（手动指定或没有候选时为 0），只用于界面提示。
    public func forcedDetection(_ image: CGImage, gutterX: Int? = nil) -> Detection {
        if let gutterX {
            return detection(width: image.width, height: image.height, gutterX: gutterX, confidence: 0, trimsGutter: false)
        }
        if let found = detect(image) {
            return detection(width: image.width, height: image.height, gutterX: found.gutterX, confidence: found.confidence, trimsGutter: false)
        }
        return detection(width: image.width, height: image.height, gutterX: image.width / 2, confidence: 0, trimsGutter: false)
    }

    /// 手动拆分成左、右两页（见 `forcedDetection`）。图太窄无法裁切时原样返回一页。
    public func forceSplit(_ image: CGImage, gutterX: Int? = nil) -> [CGImage] {
        guard image.width >= 4 else { return [image] }
        let detection = forcedDetection(image, gutterX: gutterX)
        guard let left = image.cropping(to: detection.left), let right = image.cropping(to: detection.right) else { return [image] }
        return [left, right]
    }

    public func shouldSplit(_ detection: Detection) -> Bool { detection.confidence >= minimumConfidence }

    /// 拆页：置信度够时返回左、右两页；否则原样返回一页。
    public func split(_ image: CGImage) -> [CGImage] {
        guard let detection = detect(image), shouldSplit(detection),
              let left = image.cropping(to: detection.left),
              let right = image.cropping(to: detection.right)
        else { return [image] }
        return [left, right]
    }

    // MARK: - 分析

    struct Plane {
        var width: Int
        var height: Int
        /// 亮度 0...255，行优先
        var values: [Float]
    }

    /// 整数倍平均缩小成亮度图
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
        return Plane(width: sw, height: sh, values: sums.map { $0 / n })
    }

    struct Found {
        var column: Int
        var confidence: Double
        /// 调试用
        var depth: Double
        var sideText: Double
        var gutterText: Double
    }

    func findGutter(_ plane: Plane) -> Found? {
        let w = plane.width, h = plane.height
        // 只看中间 80% 的行：上下边缘常有桌面、手指、页眉
        let y0 = h / 10, y1 = h - h / 10
        let rows = y1 - y0
        guard rows > 8, w > 32 else { return nil }

        // 每列「纸面亮度」= 第 90 百分位（文字只占一小部分，高百分位基本是纸）
        // 每列「文字比例」= 纵向亮度跳变明显的行的比例。书脊阴影沿纵向几乎不变，不会被当成文字
        var paper = [Float](repeating: 0, count: w)
        var text = [Float](repeating: 0, count: w)
        var column = [Float](repeating: 0, count: rows)
        for x in 0..<w {
            for y in y0..<y1 { column[y - y0] = plane.values[y * w + x] }
            paper[x] = Self.percentile(column, 0.9)
            let threshold = max(8, paper[x] * 0.12)
            var edges = 0
            for y in (y0 + 1)..<(y1 - 1) where abs(plane.values[(y + 1) * w + x] - plane.values[(y - 1) * w + x]) > threshold {
                edges += 1
            }
            text[x] = Float(edges) / Float(rows)
        }
        let smoothPaper = Self.boxMean(paper, radius: max(1, w / 200))
        let gutterText = Self.boxMean(text, radius: max(1, w / 100))

        // 文字两侧的典型密度：用来判断中缝附近是不是「空白」
        let lo = Int(Double(w) * searchRange.lowerBound), hi = Int(Double(w) * searchRange.upperBound)
        guard hi > lo else { return nil }
        let margin = max(2, w * 3 / 100)
        var best: (x: Int, value: Float)?
        for x in lo...min(hi, w - 1) {
            let left = Self.mean(text, max(0, w / 20)..<max(1, x - margin))
            let right = Self.mean(text, min(w - 1, x + margin)..<max(min(w - 1, x + margin) + 1, w - w / 20))
            let side = min(left, right)
            // 中缝附近要明显比两侧稀疏
            guard side > 0, gutterText[x] <= side * 0.25 else { continue }
            if best == nil || smoothPaper[x] < best!.value { best = (x, smoothPaper[x]) }
        }
        guard let gutter = best else { return Found(column: w / 2, confidence: 0, depth: 0, sideText: 0, gutterText: 1) }
        let g = gutter.x

        // 阴影深度：两侧参考区（离中缝 6%–15%）的纸面亮度中位数，取较暗的一侧
        let near = w * 6 / 100, far = w * 15 / 100
        let leftRef = Self.percentile(Array(smoothPaper[max(0, g - far)..<max(1, g - near)]), 0.5)
        let rightRef = Self.percentile(Array(smoothPaper[min(w - 1, g + near)..<min(w, g + far)]), 0.5)
        let reference = max(leftRef, rightRef)
        let depth = reference > 0 ? Double(min(leftRef, rightRef) - gutter.value) / Double(reference) : 0
        // 暗 3% 以下当成没有书脊阴影，暗 12% 以上满分
        let depthScore = max(0, min(1, (depth - 0.03) / 0.09))

        let leftText = Self.mean(text, max(0, w / 20)..<max(1, g - margin))
        let rightText = Self.mean(text, min(w - 1, g + margin)..<max(min(w - 1, g + margin) + 1, w - w / 20))
        let sideText = Double(min(leftText, rightText))
        // 两侧都要有一页文字：每列平均 1% 以下的行有文字跳变算空白，3% 满分（合成跨页约 6%，单页偏空的一侧约 0.3%）
        let textScore = max(0, min(1, (sideText - 0.01) / 0.02))
        return Found(column: g, confidence: depthScore * textScore, depth: depth, sideText: sideText,
                     gutterText: Double(gutterText[g]))
    }

    static func percentile(_ values: [Float], _ q: Double) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * q))]
    }

    static func mean(_ values: [Float], _ range: Range<Int>) -> Float {
        let r = range.clamped(to: 0..<values.count)
        guard !r.isEmpty else { return 0 }
        return values[r].reduce(0, +) / Float(r.count)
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
