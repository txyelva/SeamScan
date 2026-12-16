import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins

public struct StitchRedaction: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case mosaic, blur
    }

    public let kind: Kind
    /// 拼接画布左上角为原点，单位为原图像素。
    public let points: [CGPoint]
    public let radius: CGFloat
    private let rectangle: CGRect?

    public init(kind: Kind, points: [CGPoint], radius: CGFloat) {
        self.kind = kind
        self.points = points
        self.radius = radius
        self.rectangle = nil
    }

    public init(kind: Kind, rectangle: CGRect) {
        self.kind = kind
        self.rectangle = rectangle.standardized
        self.points = []
        self.radius = 0
    }

    public var isEmpty: Bool {
        rectangle.map { $0.isEmpty || $0.isInfinite } ?? points.isEmpty
    }

    public func shifted(dy: CGFloat) -> Self {
        shifted(dx: 0, dy: dy)
    }

    public func shifted(dx: CGFloat, dy: CGFloat) -> Self {
        if let rectangle { return Self(kind: kind, rectangle: rectangle.offsetBy(dx: dx, dy: dy)) }
        return Self(kind: kind, points: points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }, radius: radius)
    }

    private var bounds: CGRect {
        points.reduce(CGRect.null) { bounds, point in
            bounds.union(CGRect(x: point.x, y: point.y, width: 0, height: 0))
        }.insetBy(dx: -radius, dy: -radius)
    }

    fileprivate func intersects(_ rows: Range<Int>) -> Bool {
        if let rectangle { return !isEmpty && rectangle.minY < CGFloat(rows.upperBound) && rectangle.maxY > CGFloat(rows.lowerBound) }
        guard !points.isEmpty, radius.isFinite, radius > 0 else { return false }
        return bounds.minY < CGFloat(rows.upperBound) && bounds.maxY > CGFloat(rows.lowerBound)
    }

    fileprivate func clip(_ context: CGContext, bottom: Int) {
        if let rectangle {
            context.clip(to: CGRect(x: rectangle.minX, y: CGFloat(bottom) - rectangle.maxY,
                                    width: rectangle.width, height: rectangle.height))
            return
        }
        guard let first = points.first else { return }
        func flip(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: CGFloat(bottom) - p.y) }
        let start = flip(first)
        if points.dropFirst().allSatisfy({ $0 == first }) {
            context.addEllipse(in: CGRect(
                x: start.x - radius, y: start.y - radius, width: 2 * radius, height: 2 * radius
            ))
        } else {
            context.move(to: start)
            for point in points.dropFirst() { context.addLine(to: flip(point)) }
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(2 * radius)
            context.replacePathWithStrokedPath()
        }
        context.clip()
    }
}

/// 按需生成已合成并打码的原尺寸图块，预览和分片导出使用同一效果。
public struct StitchRedactedSource: StitchImageSource {
    private static let tileHeight = 768
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    private let basePlan: StitchPlan
    private let source: any StitchImageSource
    private let redactions: [StitchRedaction]
    private let statusBar: StitchStatusBar?

    public init(
        plan: StitchPlan, source: any StitchImageSource, redactions: [StitchRedaction],
        statusBar: StitchStatusBar? = nil
    ) {
        basePlan = plan
        self.source = source
        self.redactions = redactions
        self.statusBar = statusBar
    }

    public var count: Int {
        (Int(basePlan.canvasSize.height) + Self.tileHeight - 1) / Self.tileHeight
    }

    public var plan: StitchPlan {
        let segments = (0..<count).map { index in
            StitchSegment(
                sourceIndex: index,
                sourceRect: CGRect(x: 0, y: 0, width: basePlan.canvasSize.width, height: CGFloat(rows(at: index).count)),
                destinationY: rows(at: index).lowerBound
            )
        }
        return StitchPlan(
            canvasSize: basePlan.canvasSize, fixedRegions: basePlan.fixedRegions,
            segments: segments, seams: basePlan.seams
        )
    }

    public func pixelSize(at index: Int) throws -> CGSize {
        CGSize(width: basePlan.canvasSize.width, height: CGFloat(rows(at: index).count))
    }

    public func image(at index: Int) throws -> CGImage {
        try image(rows: rows(at: index))
    }

    public func analysisImage(at index: Int, width: Int) throws -> CGImage {
        let image = try image(at: index)
        guard image.width > width else { return image }
        let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
        return try ImageScaling.resize(image, to: CGSize(width: width, height: height))
    }

    public func image(rows region: Range<Int>) throws -> CGImage {
        try Task.checkCancellation()
        let width = Int(basePlan.canvasSize.width)
        let height = Int(basePlan.canvasSize.height)
        guard width > 0, !region.isEmpty, region.lowerBound >= 0, region.upperBound <= height else {
            throw StitchError.renderFailed
        }
        let strokes = redactions.filter { $0.intersects(region) }
        let renderer = CoreGraphicsStitchRenderer()
        guard !strokes.isEmpty else {
            let image = try renderer.render(StitchPlanRegion.rows(region, of: basePlan), source: source)
            return try statusBar?.apply(to: image, rows: region) ?? image
        }

        let strength = max(12, min(48, width / 45))
        let margin = strength * 4
        let padded = max(0, region.lowerBound - margin)..<min(height, region.upperBound + margin)
        let originalTile = try renderer.render(StitchPlanRegion.rows(padded, of: basePlan), source: source)
        let base = try statusBar?.apply(to: originalTile, rows: padded) ?? originalTile
        let canvas = CGRect(x: 0, y: height - padded.upperBound, width: width, height: padded.count)
        let output = CGRect(x: 0, y: height - region.upperBound, width: width, height: region.count)
        let input = CIImage(cgImage: base).transformed(by: CGAffineTransform(translationX: 0, y: canvas.minY))
        guard let context = CGContext(
            data: nil, width: width, height: region.count, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let original = base.cropping(to: CGRect(
            x: 0, y: region.lowerBound - padded.lowerBound, width: width, height: region.count
        )) else { throw StitchError.renderFailed }

        let rect = CGRect(x: 0, y: 0, width: width, height: region.count)
        context.draw(original, in: rect)
        var effects: [StitchRedaction.Kind: CGImage] = [:]
        for stroke in strokes {
            try Task.checkCancellation()
            let effect: CGImage
            if let cached = effects[stroke.kind] {
                effect = cached
            } else {
                effect = try Self.effect(stroke.kind, input: input, output: output, strength: Float(strength))
                effects[stroke.kind] = effect
            }
            context.saveGState()
            stroke.clip(context, bottom: region.upperBound)
            context.draw(effect, in: rect)
            context.restoreGState()
        }
        guard let image = context.makeImage() else { throw StitchError.renderFailed }
        return image
    }

    private func rows(at index: Int) -> Range<Int> {
        let top = index * Self.tileHeight
        return top..<min(top + Self.tileHeight, Int(basePlan.canvasSize.height))
    }

    private static func effect(
        _ kind: StitchRedaction.Kind, input: CIImage, output: CGRect, strength: Float
    ) throws -> CGImage {
        let filtered: CIImage?
        switch kind {
        case .mosaic:
            let filter = CIFilter.pixellate()
            filter.inputImage = input.clampedToExtent()
            filter.center = .zero
            filter.scale = strength
            filtered = filter.outputImage
        case .blur:
            let filter = CIFilter.gaussianBlur()
            filter.inputImage = input.clampedToExtent()
            filter.radius = strength
            filtered = filter.outputImage
        }
        guard let filtered, let image = ciContext.createCGImage(filtered, from: output) else {
            throw StitchError.renderFailed
        }
        return image
    }
}
