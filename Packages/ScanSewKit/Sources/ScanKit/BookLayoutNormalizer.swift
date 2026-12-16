import CoreGraphics
import Foundation

/// Places cleaned book-page rasters on one canvas. It keeps the entire source raster inside
/// the output and uses the detected ink bounds to center text pages.
public struct BookLayoutNormalizer: Sendable {
    public enum Style: Sendable {
        /// Uses repeated horizontal glyph spacing as evidence of running text.
        case automatic
        case text
        /// Fits the entire page uniformly, including any full-bleed content.
        case artwork
    }

    public struct Page: Sendable {
        public let image: CGImage
        public let style: Style

        public init(_ image: CGImage, style: Style = .automatic) {
            self.image = image
            self.style = style
        }
    }

    public struct Placement: Codable, Equatable, Sendable {
        public let inputSize: CGSize
        public let outputSize: CGSize
        /// Area occupied by the original raster, in output pixels from the top left.
        public let imageRect: CGRect
        /// Horizontal glyph correction before uniform fitting.
        public let glyphScale: Double

        public func outputRect(forSourceRect rect: CGRect) -> CGRect {
            let sx = imageRect.width / inputSize.width
            let sy = imageRect.height / inputSize.height
            return CGRect(x: imageRect.minX + rect.minX * sx, y: imageRect.minY + rect.minY * sy,
                          width: rect.width * sx, height: rect.height * sy)
        }

        /// Compose with `DewarpMapping.outputBox` for OCR in the normalized page.
        public func outputBox(forSourceBox box: CGRect) -> CGRect {
            let pixel = CGRect(x: box.minX * inputSize.width, y: (1 - box.maxY) * inputSize.height,
                               width: box.width * inputSize.width, height: box.height * inputSize.height)
            let mapped = outputRect(forSourceRect: pixel)
            return CGRect(x: mapped.minX / outputSize.width, y: 1 - mapped.maxY / outputSize.height,
                          width: mapped.width / outputSize.width, height: mapped.height / outputSize.height)
        }
    }

    public struct Result: Sendable {
        public let image: CGImage
        public let placement: Placement
    }

    /// Height divided by width. nil uses the median ratio of the supplied pages.
    public var heightToWidth: Double?
    /// nil uses the median input width.
    public var outputWidth: Int?
    public var horizontalMargin = 0.07
    public var verticalMargin = 0.055
    public var correctGlyphAspect = true

    public init(heightToWidth: Double? = nil, outputWidth: Int? = nil) {
        self.heightToWidth = heightToWidth
        self.outputWidth = outputWidth
    }

    public func normalize(_ page: Page) throws -> Result {
        try normalize([page])[0]
    }

    public func normalize(_ pages: [Page]) throws -> [Result] {
        guard !pages.isEmpty else { return [] }
        let widths = pages.map { Double($0.image.width) }.sorted()
        let ratios = pages.map { Double($0.image.height) / Double($0.image.width) }.sorted()
        func median(_ values: [Double]) -> Double {
            (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
        }
        let width = outputWidth ?? Int(median(widths).rounded())
        let ratio = heightToWidth ?? median(ratios)
        let requestedHeight = Double(width) * ratio
        guard width > 0, requestedHeight.isFinite, requestedHeight >= 1,
              requestedHeight < Double(Int.max), horizontalMargin.isFinite, verticalMargin.isFinite,
              (0..<0.5).contains(horizontalMargin), (0..<0.5).contains(verticalMargin) else {
            throw ScanError.processingFailed
        }
        let height = Int(requestedHeight.rounded())
        guard width <= Int.max / 4 / height else { throw ScanError.processingFailed }
        return try pages.map { page in
            try Task.checkCancellation()
            return try normalize(page, width: width, height: height)
        }
    }

    private func normalize(_ page: Page, width: Int, height: Int) throws -> Result {
        let image = page.image
        let size = CGSize(width: image.width, height: image.height)
        let full = CGRect(origin: .zero, size: size)
        guard let small = PageRaster(image, maxLongSide: 1200), let features = PageFeatures(small),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ScanError.processingFailed
        }
        let aspect = page.style == .artwork ? nil
            : PageGeometry.glyphAspect(ink: features.ink, width: small.width, height: small.height)
        let isText = page.style == .text || aspect != nil
        var glyphScale = 1.0
        if correctGlyphAspect, let aspect {
            // Use the same typography thresholds as the earlier page polish. Only correct the
            // amount outside the acceptable band, so a second pass leaves a corrected page alone.
            let reference = PagePolish()
            let low = reference.glyphAspectReference * (1 - reference.aspectTolerance)
            let high = reference.glyphAspectReference * (1 + reference.aspectTolerance)
            let correction = min(high, max(low, aspect.ratio)) / aspect.ratio
            if abs(correction - 1) <= reference.maximumAspectCorrection { glyphScale = correction }
        }

        let content = isText ? Self.inkBounds(features, in: size) ?? full : full
        let middle = CGPoint(x: content.midX, y: content.midY)
        let ow = Double(width), oh = Double(height)
        // Fit both the centered ink envelope (with margins) and the entire source (without
        // clipping). The second constraint protects pale ornament, frames and folios.
        let scale = min(ow * (1 - 2 * horizontalMargin) / (content.width * glyphScale),
                        oh * (1 - 2 * verticalMargin) / content.height,
                        ow / (2 * max(middle.x, size.width - middle.x) * glyphScale),
                        oh / (2 * max(middle.y, size.height - middle.y)))
        let sx = scale * glyphScale
        let rect = CGRect(x: ow / 2 - middle.x * sx, y: oh / 2 - middle.y * scale,
                          width: size.width * sx, height: size.height * scale)
        let paper = features.paper
        canvas.setFillColor(red: CGFloat(paper.r / 255), green: CGFloat(paper.g / 255), blue: CGFloat(paper.b / 255), alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: rect.minX, y: oh - rect.maxY, width: rect.width, height: rect.height))
        guard let result = canvas.makeImage() else { throw ScanError.processingFailed }
        return Result(image: result, placement: Placement(inputSize: size, outputSize: CGSize(width: width, height: height),
                                                         imageRect: rect, glyphScale: glyphScale))
    }

    private static func inkBounds(_ features: PageFeatures, in size: CGSize) -> CGRect? {
        let w = features.width, h = features.height
        var columns = [Int](repeating: 0, count: w), rows = [Int](repeating: 0, count: h)
        for y in 0..<h {
            for x in 0..<w where features.ink[y * w + x] {
                columns[x] += 1
                rows[y] += 1
            }
        }
        guard let left = columns.firstIndex(where: { $0 >= 2 }), let right = columns.lastIndex(where: { $0 >= 2 }),
              let top = rows.firstIndex(where: { $0 >= 2 }), let bottom = rows.lastIndex(where: { $0 >= 2 }) else { return nil }
        let sx = size.width / Double(w), sy = size.height / Double(h)
        return CGRect(x: Double(left) * sx, y: Double(top) * sy,
                      width: Double(right + 1 - left) * sx, height: Double(bottom + 1 - top) * sy)
    }
}
