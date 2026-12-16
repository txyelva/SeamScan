import CoreGraphics
import CoreText
import Foundation
import StitchKit

public struct MarkupRenderer: MarkupRendering {
    public enum Failure: Error { case renderFailed, emptyCrop }

    public init() {}

    public func render(_ document: MarkupDocument) throws -> CGImage {
        try render(document, crop: nil)
    }

    public func render(_ document: MarkupDocument, crop: CGRect?) throws -> CGImage {
        let base = document.baseImage
        let bounds = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        let region = crop?.standardized.integral.intersection(bounds) ?? bounds
        guard !region.isEmpty else { throw Failure.emptyCrop }
        let strokes = document.items.compactMap(\.stitchRedaction)
        let pixelated: CGImage?
        if strokes.isEmpty {
            pixelated = nil
        } else {
            let plan = StitchPlan(canvasSize: bounds.size, fixedRegions: .none,
                segments: [StitchSegment(sourceIndex: 0, sourceRect: bounds, destinationY: 0)], seams: [])
            pixelated = try StitchRedactedSource(plan: plan, source: InMemoryImageSource([base]),
                redactions: strokes).image(rows: 0..<base.height)
        }
        guard let context = CGContext(data: nil, width: base.width, height: base.height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.renderFailed }
        context.draw(pixelated ?? base, in: bounds)
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for item in document.items { draw(item, in: context) }
        guard let result = context.makeImage() else { throw Failure.renderFailed }
        if region == bounds { return result }
        guard let cropped = result.cropping(to: region) else { throw Failure.emptyCrop }
        return cropped
    }

    private func draw(_ item: MarkupItem, in context: CGContext) {
        switch item {
        case let .rect(bounds, color, width):
            context.setStrokeColor(color.cgColor)
            context.stroke(bounds, width: width)
        case let .arrow(start, end, color, width):
            let length = hypot(end.x - start.x, end.y - start.y)
            guard length > 0 else { return }
            let dx = (end.x - start.x) / length
            let dy = (end.y - start.y) / length
            let head = min(length, max(width * 4, 10))
            let neck = CGPoint(x: end.x - dx * head, y: end.y - dy * head)
            let half = head * 0.44
            context.setStrokeColor(color.cgColor)
            context.setFillColor(color.cgColor)
            context.setLineWidth(width)
            if head < length {
                context.move(to: start)
                context.addLine(to: neck)
                context.strokePath()
            }
            context.move(to: end)
            context.addLine(to: CGPoint(x: neck.x - dy * half, y: neck.y + dx * half))
            context.addLine(to: CGPoint(x: neck.x + dy * half, y: neck.y - dx * half))
            context.closePath()
            context.fillPath()
        case let .text(origin, text, color, size):
            for (index, row) in text.components(separatedBy: .newlines).enumerated() {
                let line = Self.line(row, color: color.cgColor, size: size)
                let metrics = Self.metrics(line)
                let baseline = CGPoint(x: origin.x + 4, y: origin.y + CGFloat(index) * (size + 8) + metrics.ascent + 3)
                let background: CGFloat = color.red > 160 || color.green > 160 || color.blue > 160 ? 0 : 1
                context.setFillColor(gray: background, alpha: 0.82)
                context.fill(CGRect(x: baseline.x - 4, y: baseline.y - metrics.ascent - 3,
                                    width: metrics.width + 8, height: metrics.ascent + metrics.descent + 6))
                Self.draw(line, baseline: baseline, in: context)
            }
        case let .counter(center, number, color, radius):
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                           width: radius * 2, height: radius * 2))
            let label = String(number)
            let line = Self.line(label, color: CGColor(gray: 1, alpha: 1),
                                 size: radius * min(1.25, 2.7 / CGFloat(label.count)))
            let metrics = Self.metrics(line)
            Self.draw(line, baseline: CGPoint(x: center.x - metrics.width / 2,
                y: center.y + (metrics.ascent - metrics.descent) / 2), in: context)
        case let .highlight(bounds, color):
            context.setFillColor(color.cgColor.copy(alpha: color.cgColor.alpha * 0.35) ?? color.cgColor)
            context.fill(bounds)
        case .mosaic:
            break
        }
    }

    private static func line(_ text: String, color: CGColor, size: CGFloat) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, size, nil),
            .init(kCTForegroundColorAttributeName as String): color
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func metrics(_ line: CTLine) -> (width: CGFloat, ascent: CGFloat, descent: CGFloat) {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        return (CGFloat(width), ascent, descent)
    }

    private static func draw(_ line: CTLine, baseline: CGPoint, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: baseline.x, y: baseline.y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

private extension MarkupColor {
    var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255,
                blue: CGFloat(blue) / 255, alpha: CGFloat(alpha) / 255)
    }
}
