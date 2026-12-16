import CoreGraphics
import CoreText
import Foundation

/// 仅在能确定原图状态栏高度时整理画布顶部。
public struct StitchStatusBar: Equatable, Sendable {
    let height: Int
    let top: Int

    public init?(sourceSize: CGSize, fixedTop: Int, croppedTop: Int = 0) {
        let height: Int
        switch (Int(sourceSize.width), Int(sourceSize.height)) {
        case (1179, 2556), (1206, 2622), (1260, 2736), (1290, 2796), (1320, 2868):
            height = 150
        case (1080, 2340), (1125, 2436), (1170, 2532), (1242, 2688):
            height = 132
        case (828, 1792):
            height = 88
        case (750, 1334):
            height = 40
        default:
            return nil
        }
        guard fixedTop >= height, (0..<height).contains(croppedTop) else { return nil }
        self.height = height
        top = -croppedTop
    }

    var bottom: Int { top + height }

    func touches(_ rows: Range<Int>) -> Bool {
        rows.lowerBound < bottom && rows.upperBound > top
    }

    func apply(to image: CGImage, rows: Range<Int>) throws -> CGImage {
        guard touches(rows) else { return image }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { throw StitchError.renderFailed }

        let sampleY = min(image.height - 1, max(0, bottom - rows.lowerBound - 2))
        let left = try backgroundColor(image, x: image.width / 20, y: sampleY, space: space)
        let right = try backgroundColor(image, x: image.width - image.width / 20 - 1, y: sampleY, space: space)
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.draw(image, in: rect)
        let band = CGRect(x: 0, y: rows.upperBound - bottom, width: image.width, height: height)
        context.saveGState()
        context.clip(to: band)
        if let gradient = CGGradient(colorsSpace: space, colors: [left, right] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: image.width, y: 0), options: [])
        } else {
            context.setFillColor(left)
            context.fill(band)
        }

        let scale = CGFloat(image.width) / 400
        let fontSize = 16 * scale
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
            ?? CTFontCreateWithName("HelveticaNeue-Medium" as CFString, fontSize, nil)
        let y = band.midY - fontSize * 0.26
        let time = NSAttributedString(string: "9:41", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): foreground(over: left),
        ])
        context.textPosition = CGPoint(x: 34 * scale, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(time), context)

        let battery = CGRect(x: rect.width - 59 * scale, y: band.midY - 5 * scale, width: 24 * scale, height: 10 * scale)
        let batteryColor = foreground(over: right)
        context.setStrokeColor(batteryColor)
        context.setFillColor(batteryColor)
        context.setLineWidth(scale)
        context.addPath(CGPath(roundedRect: battery, cornerWidth: 2 * scale, cornerHeight: 2 * scale, transform: nil))
        context.strokePath()
        context.fill(battery.insetBy(dx: 2 * scale, dy: 2 * scale))
        context.fill(CGRect(x: battery.maxX + scale, y: battery.midY - 1.6 * scale, width: 2 * scale, height: 3.2 * scale))
        context.restoreGState()
        guard let result = context.makeImage() else { throw StitchError.renderFailed }
        return result
    }

    private func foreground(over background: CGColor) -> CGColor {
        let values = background.components ?? [0, 0, 0]
        let luma = values[0] * 0.2126 + values[1] * 0.7152 + values[2] * 0.0722
        return CGColor(gray: luma > 0.55 ? 0.08 : 0.97, alpha: 1)
    }

    private func backgroundColor(_ image: CGImage, x: Int, y: Int, space: CGColorSpace) throws -> CGColor {
        guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else {
            throw StitchError.renderFailed
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        let sampled = rgba.withUnsafeMutableBytes { bytes in
            guard let sample = CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            sample.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard sampled, let color = CGColor(colorSpace: space, components: [
            CGFloat(rgba[0]) / 255, CGFloat(rgba[1]) / 255, CGFloat(rgba[2]) / 255, 1
        ]) else { throw StitchError.renderFailed }
        return color
    }
}
