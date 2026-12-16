import CoreGraphics
import Foundation

/// All distances are whole source pixels. Decorations never cover the content rect.
public enum ScreenshotFrame: String, CaseIterable, Sendable {
    case plain, phone, window, paper

    public var title: String {
        switch self {
        case .plain: "无框"
        case .phone: "手机"
        case .window: "Mac 窗口"
        case .paper: "白边"
        }
    }

    public func layout(for size: CGSize) -> Layout {
        let unit = min(64, max(1, (min(size.width, size.height) / 100).rounded()))
        switch self {
        case .plain: return Layout(self, size, 0, 0, 0)
        case .phone: return Layout(self, size, 5 * unit, 8 * unit, 6 * unit)
        case .window: return Layout(self, size, 4 * unit, 10 * unit, 4 * unit)
        case .paper: return Layout(self, size, 5 * unit, 5 * unit, 5 * unit)
        }
    }

    public struct Layout: Sendable {
        public let style: ScreenshotFrame
        public let size: CGSize
        public let side, top, bottom: CGFloat

        fileprivate init(_ style: ScreenshotFrame, _ content: CGSize, _ side: CGFloat, _ top: CGFloat, _ bottom: CGFloat) {
            self.style = style
            self.side = side
            self.top = top
            self.bottom = bottom
            size = CGSize(width: content.width + 2 * side, height: content.height + top + bottom)
        }

        /// Core Graphics coordinates, origin at the lower left.
        public func draw(in context: CGContext) {
            guard style != .plain else { return }
            context.saveGState()
            defer { context.restoreGState() }
            let bounds = CGRect(origin: .zero, size: size)
            let content = CGRect(x: side, y: bottom, width: size.width - 2 * side, height: size.height - top - bottom)
            context.addRect(bounds)
            context.addRect(content)
            context.clip(using: .evenOdd)
            let unit = side / (style == .window ? 4 : 5)
            func rounded(_ rect: CGRect, _ radius: CGFloat, _ color: CGColor) {
                context.setFillColor(color)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.fillPath()
            }
            context.setFillColor(CGColor(gray: style == .paper ? 1 : 0.92, alpha: 1))
            context.fill(bounds)
            switch style {
            case .phone:
                let body = bounds.insetBy(dx: 2 * unit, dy: 2 * unit)
                rounded(body, 5 * unit, CGColor(gray: 0.36, alpha: 1))
                rounded(body.insetBy(dx: unit / 2, dy: unit / 2), 4.5 * unit, CGColor(gray: 0.08, alpha: 1))
                let length = min(16 * unit, content.width * 0.35)
                rounded(CGRect(x: bounds.midX - length / 2, y: content.maxY + 2 * unit,
                               width: length, height: unit), unit / 2, CGColor(gray: 0.31, alpha: 1))
            case .window:
                rounded(bounds.insetBy(dx: 3 * unit, dy: 3 * unit), 2 * unit, CGColor(gray: 0.75, alpha: 1))
                rounded(bounds.insetBy(dx: 3.25 * unit, dy: 3.25 * unit), 1.75 * unit, CGColor(gray: 0.985, alpha: 1))
                let colors = [CGColor(red: 1, green: 0.37, blue: 0.34, alpha: 1),
                              CGColor(red: 1, green: 0.74, blue: 0.18, alpha: 1),
                              CGColor(red: 0.16, green: 0.78, blue: 0.25, alpha: 1)]
                let d = min(2 * unit, content.width / 6)
                for (index, color) in colors.enumerated() {
                    context.setFillColor(color)
                    context.fillEllipse(in: CGRect(x: side + d * (0.5 + 1.5 * CGFloat(index)),
                                                   y: content.maxY + 3 * unit - d / 2, width: d, height: d))
                }
            case .paper, .plain: break
            }
        }
    }

    public func applying(to image: CGImage) throws -> CGImage {
        guard self != .plain else { return image }
        let original = CGSize(width: image.width, height: image.height)
        let layout = layout(for: original)
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: Int(layout.size.width), height: Int(layout.size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw StitchError.renderFailed
        }
        layout.draw(in: context)
        context.draw(image, in: CGRect(origin: CGPoint(x: layout.side, y: layout.bottom), size: original))
        guard let output = context.makeImage() else { throw StitchError.renderFailed }
        return output
    }
}
