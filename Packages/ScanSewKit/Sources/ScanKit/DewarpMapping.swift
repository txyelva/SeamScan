import CoreGraphics
import Foundation

/// 压平前后的坐标对应。页面显示、PDF 文字层和搜索高亮都使用最终画布的坐标。
///
/// 横轴沿弧长单调展开，纵轴在对应的源列内单调拉直。省略横向节点的旧版记录保持横轴恒等。
/// `Dewarp.mapping(for:)` 返回 nil 表示不压平（低置信度、本来就平、页边很窄有内容），这时文字框原样使用（恒等映射）。
public struct DewarpMapping: Codable, Sendable, Equatable {
    /// 建模时的图像尺寸（像素）。压平和换算都要求同样尺寸
    public let width: Int
    public let height: Int
    let rows: [Double]
    let levels: [Double]
    let p: [Double]
    let q: [Double]
    let x0: Double, x1: Double
    let yCenter: Double, yScale: Double
    let extrapolation: Double
    let targets: [Double]
    let pitch: Double
    let horizontal: [Double]?
    let baselineAdjustments: [BookBaselineAdjustment]?
    let textPageColumns: ClosedRange<Double>?

    init(_ analysis: Dewarp.Analysis, width: Int, height: Int) {
        self.width = width
        self.height = height
        rows = analysis.rows
        levels = analysis.levels
        p = analysis.p
        q = analysis.q
        x0 = analysis.x0
        x1 = analysis.x1
        yCenter = analysis.yCenter
        yScale = analysis.yScale
        extrapolation = analysis.extrapolation
        targets = analysis.targets
        pitch = analysis.pitch
        horizontal = analysis.horizontal
        baselineAdjustments = analysis.baselineAdjustments
        textPageColumns = analysis.textPageColumns
    }

    fileprivate var isValidSidecar: Bool {
        guard width > 0, height > 0, rows.count == levels.count, rows.count == targets.count,
              !rows.isEmpty, p.count >= 4, p.count == q.count, x1 > x0, yScale > 0, pitch > 0,
              zip(targets, targets.dropFirst()).allSatisfy({ $0 < $1 }) else { return false }
        if let baselineAdjustments {
            guard baselineAdjustments.count == rows.count,
                  baselineAdjustments.allSatisfy(\.isValid) else { return false }
        }
        if let textPageColumns {
            guard textPageColumns.lowerBound >= 0, textPageColumns.upperBound <= Double(width),
                  textPageColumns.upperBound - textPageColumns.lowerBound >= Double(width) * 0.70 else { return false }
        }
        if let horizontal {
            guard horizontal.count >= 2, horizontal.first == 0,
                  abs((horizontal.last ?? 0) - Double(width)) < 0.001,
                  zip(horizontal, horizontal.dropFirst()).allSatisfy({ $0 < $1 }) else { return false }
        }
        return true
    }

    var analysis: Dewarp.Analysis {
        var model = Dewarp.Analysis(rows: rows, levels: levels, p: p, q: q, x0: x0, x1: x1,
                                    yCenter: yCenter, yScale: yScale, targets: targets, maxShift: 0)
        model.extrapolation = extrapolation
        model.pitch = pitch
        model.horizontal = horizontal
        model.baselineAdjustments = baselineAdjustments
        model.textPageColumns = textPageColumns
        return model
    }

    /// 像素边界坐标，原点左上；首个像素中心为 (0.5, 0.5)。
    public func outputPoint(forSourcePoint point: CGPoint) -> CGPoint {
        let column = displacement(atColumn: point.x)
        let y = Self.outputY(forSourceY: Double(point.y) - 0.5, column: column) + 0.5
        return CGPoint(x: outputX(point.x), y: y)
    }

    /// 反查展示像素的取样位置，与图像重采样共用横纵映射。
    public func sourcePoint(forOutputPoint point: CGPoint) -> CGPoint {
        let x = Self.sourceX(point.x, width: width, nodes: horizontal)
        let y = Double(point.y)
        return CGPoint(x: x, y: Self.sourceY(y, column: displacement(atColumn: x)))
    }

    func outputX(_ x: Double) -> Double {
        guard let nodes = horizontal, nodes.count >= 2, x > 0, x < Double(width) else { return x }
        let u = x / Double(width) * Double(nodes.count - 1)
        let i = min(nodes.count - 2, Int(u))
        return nodes[i] + (u - Double(i)) * (nodes[i + 1] - nodes[i])
    }

    static func sourceX(_ x: Double, width: Int, nodes: [Double]?) -> Double {
        guard let nodes, nodes.count >= 2, x > 0, x < Double(width) else { return x }
        var lo = 0, hi = nodes.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if nodes[mid] <= x { lo = mid } else { hi = mid }
        }
        return (Double(lo) + (x - nodes[lo]) / (nodes[hi] - nodes[lo])) * Double(width) / Double(nodes.count - 1)
    }

    static func sourceY(_ y: Double, column: [Float]) -> Double {
        let u = max(0, min(Double(column.count - 1), y - 0.5))
        let i = Int(u), j = min(column.count - 1, i + 1)
        return y + Double(column[i]) + (u - Double(i)) * Double(column[j] - column[i])
    }

    /// 一列的纵向位移：压平后第 y 行取原图的 y + d[y]（与 `Dewarp.remap` 相同）
    func displacement(atColumn x: Double) -> [Float] {
        let model = analysis
        let shifts = (0..<model.lineCount).map { model.lineY($0, at: x) - targets[$0] }
        var column = [Float](repeating: 0, count: height)
        Dewarp.columnDisplacement(lineShifts: shifts, targets: targets, pitch: pitch, into: &column)
        return column
    }

    /// 原图上的 y（像素，左上角原点）在这一列压平后的位置：解 y + d(y) = sourceY（整列单调，线性插值）
    static func outputY(forSourceY sourceY: Double, column: [Float]) -> Double {
        let n = column.count
        guard n > 1 else { return sourceY }
        func f(_ y: Int) -> Double { Double(y) + Double(column[y]) }
        if sourceY <= f(0) { return sourceY - Double(column[0]) }
        if sourceY >= f(n - 1) { return sourceY - Double(column[n - 1]) }
        var lo = 0, hi = n - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if f(mid) <= sourceY { lo = mid } else { hi = mid }
        }
        let a = f(lo), b = f(hi)
        return Double(lo) + (b > a ? (sourceY - a) / (b - a) : 0)
    }

    /// 原图上的框（像素，左上角原点）→ 压平后的框。
    ///
    /// OCR 给出的整行外框是弯曲字行的包络。反解其上沿的最小源 y 和下沿的最大源 y，
    /// 得到展平后的字行高度。对跨行或只有很少笔画的框，保留原框高度以避免过度收缩。
    public func outputRect(forSourceRect rect: CGRect) -> CGRect {
        guard rect.width > 0, rect.height > 0 else { return rect }
        let left = max(0, Double(rect.minX)), right = min(Double(width), Double(rect.maxX))
        guard right > left else { return rect }
        let samples = max(2, min(128, Int(((right - left) / 6).rounded(.up)) + 1))
        var top = -Double.infinity, bottom = Double.infinity
        var centers: [Double] = []
        for s in 0..<samples {
            let column = displacement(atColumn: left + (right - left) * Double(s) / Double(samples - 1))
            let upper = Self.outputY(forSourceY: rect.minY - 0.5, column: column) + 0.5
            let lower = Self.outputY(forSourceY: rect.maxY - 0.5, column: column) + 0.5
            top = max(top, upper)
            bottom = min(bottom, lower)
            centers.append((upper + lower) * 0.5)
        }
        if bottom - top < rect.height * 0.25 {
            let center = centers.sorted()[samples / 2]
            top = center - rect.height / 2
            bottom = top + rect.height
        }
        let x = outputX(rect.minX)
        return CGRect(x: x, y: top, width: outputX(rect.maxX) - x, height: bottom - top)
    }

    /// Vision 的归一化框（0...1，左下角原点）→ 压平后的归一化框
    public func outputBox(forSourceBox box: CGRect) -> CGRect {
        let w = Double(width), h = Double(height)
        let pixel = CGRect(x: Double(box.minX) * w, y: (1 - Double(box.maxY)) * h,
                           width: Double(box.width) * w, height: Double(box.height) * h)
        let mapped = outputRect(forSourceRect: pixel)
        return CGRect(x: Double(mapped.minX) / w, y: 1 - Double(mapped.maxY) / h,
                      width: Double(mapped.width) / w, height: Double(mapped.height) / h)
    }

    /// Projects a normalized rectangle from the flat OCR raster onto the original raster.
    public func sourceBox(forOutputBox box: CGRect) -> CGRect {
        guard !box.isEmpty, [box.minX, box.minY, box.maxX, box.maxY].allSatisfy(\.isFinite) else { return box }
        let w = Double(width), h = Double(height)
        let left = box.minX * w, right = box.maxX * w
        let top = (1 - box.maxY) * h, bottom = (1 - box.minY) * h
        let count = max(2, min(128, Int(((right - left) / 12).rounded(.up)) + 1))
        var minX = Double.infinity, maxX = -Double.infinity
        var minY = Double.infinity, maxY = -Double.infinity
        for index in 0..<count {
            let x = left + (right - left) * Double(index) / Double(count - 1)
            let sx = Self.sourceX(x, width: width, nodes: horizontal)
            let column = displacement(atColumn: sx)
            let a = Self.sourceY(top, column: column), b = Self.sourceY(bottom, column: column)
            minX = min(minX, sx)
            maxX = max(maxX, sx)
            minY = min(minY, a)
            maxY = max(maxY, b)
        }
        return CGRect(x: minX / w, y: 1 - maxY / h, width: (maxX - minX) / w, height: (maxY - minY) / h)
    }
}

extension Dewarp {
    /// 找整页弯曲模型并给出坐标对应。nil = 不压平（低置信度、本来就平、页边很窄有内容），文字框原样使用。
    public func mapping(for image: CGImage) -> DewarpMapping? {
        analyze(image).map { DewarpMapping($0, width: image.width, height: image.height) }
    }

    /// 按已有的模型压平一张同样尺寸的图（例如先在彩色原图上建模，再压平套过滤镜的图）。
    /// 与 `apply(_:)` 对同一张图的输出逐字节相同。
    public func apply(_ image: CGImage, mapping: DewarpMapping) throws -> CGImage {
        guard image.width == mapping.width, image.height == mapping.height else { throw ScanError.processingFailed }
        return try remap(image, mapping.analysis)
    }
}

extension RecognizedText {
    /// 压平前识别的文字换算到压平后的图上：文字和顺序不变，只换框。`mapping` 为 nil（不压平）时原样返回。
    public func mapped(by mapping: DewarpMapping?) -> RecognizedText {
        guard let mapping else { return self }
        return RecognizedText(lines: lines.map { line in
            var line = line
            line.boundingBox = mapping.outputBox(forSourceBox: line.boundingBox)
            line.characterBounds = line.characterBounds?.map { mapping.outputBox(forSourceBox: $0) }
            return line
        }, isCanonicalBookOCR: isCanonicalBookOCR)
    }
}

/// Mapping persisted beside the OCR source. Layout alone also changes normalized OCR boxes.
public struct PageRecognitionMapping: Codable, Sendable, Equatable {
    public let dewarp: DewarpMapping?
    public let placement: BookLayoutNormalizer.Placement?
    public let inverseDewarp: DewarpMapping?
    public let canonicalSource: Bool?

    public init?(dewarp: DewarpMapping?, placement: BookLayoutNormalizer.Placement?,
                 inverseDewarp: DewarpMapping? = nil, canonicalSource: Bool? = nil) {
        guard dewarp != nil || inverseDewarp != nil || placement != nil || canonicalSource == true,
              dewarp == nil || inverseDewarp == nil,
              dewarp?.isValidSidecar ?? true, inverseDewarp?.isValidSidecar ?? true else { return nil }
        if let placement {
            let source = placement.inputSize, output = placement.outputSize, rect = placement.imageRect
            guard [source.width, source.height, output.width, output.height, rect.width, rect.height]
                .allSatisfy({ $0.isFinite && $0 > 0 }),
                CGRect(origin: .zero, size: output).insetBy(dx: -0.001, dy: -0.001).contains(rect) else { return nil }
            if let model = dewarp ?? inverseDewarp,
               source != CGSize(width: model.width, height: model.height) { return nil }
        }
        self.dewarp = dewarp
        self.placement = placement
        self.inverseDewarp = inverseDewarp
        self.canonicalSource = canonicalSource
    }

    /// Earlier sidecars contain a bare DewarpMapping. Invalid sidecars let callers
    /// recognize the rendered page directly, avoiding an untransformed source box.
    public static func decode(_ data: Data) -> Self? {
        let decoder = JSONDecoder()
        if let mapped = try? decoder.decode(Self.self, from: data),
           let valid = Self(dewarp: mapped.dewarp, placement: mapped.placement,
                            inverseDewarp: mapped.inverseDewarp, canonicalSource: mapped.canonicalSource) { return valid }
        guard let legacy = try? decoder.decode(DewarpMapping.self, from: data) else { return nil }
        return Self(dewarp: legacy, placement: nil)
    }

    public func outputBox(forSourceBox box: CGRect) -> CGRect {
        let aligned = inverseDewarp?.sourceBox(forOutputBox: box) ?? dewarp?.outputBox(forSourceBox: box) ?? box
        let placed = placement?.outputBox(forSourceBox: aligned) ?? aligned
        let page = CGRect(x: 0, y: 0, width: 1, height: 1)
        if page.contains(placed) { return placed }
        let clipped = placed.intersection(page)
        return clipped.isNull ? .zero : clipped
    }

    public func apply(to text: RecognizedText) -> RecognizedText {
        RecognizedText(lines: text.lines.map { line in
            var line = line
            line.boundingBox = outputBox(forSourceBox: line.boundingBox)
            line.characterBounds = line.characterBounds?.map { outputBox(forSourceBox: $0) }
            return line
        }, isCanonicalBookOCR: canonicalSource == true ? true : text.isCanonicalBookOCR)
    }
}
