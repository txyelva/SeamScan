import CoreGraphics

public enum CaptureEffects {
    public static func render(_ image: CGImage, corner: CGFloat, shadow: CGFloat, sRGB: Bool,
                              shadowColor: CGColor = CGColor(gray: 0, alpha: 0.52)) -> CGImage? {
        guard corner.isFinite, shadow.isFinite, corner >= 0, shadow >= 0,
              shadow < CGFloat(Int.max / 8) else { return nil }
        if corner == 0, shadow == 0, !sRGB { return image }
        let padding = Int(ceil(shadow * 3))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let sourceSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let context = CGContext(data: nil, width: image.width + 2 * padding,
                                      height: image.height + 2 * padding, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: sRGB ? space : sourceSpace ?? space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let bounds = CGRect(x: padding, y: padding, width: image.width, height: image.height)
        let radius = min(corner, bounds.width / 2, bounds.height / 2)
        let clip = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if shadow > 0 {
            context.setShadow(offset: CGSize(width: 0, height: -shadow / 2), blur: shadow, color: shadowColor)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        context.saveGState()
        context.addPath(clip)
        context.clip()
        context.draw(image, in: bounds)
        context.restoreGState()
        if shadow > 0 { context.endTransparencyLayer() }
        return context.makeImage()
    }
}
