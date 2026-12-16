import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
@testable import ScanKit

/// 合成「手机拍摊开的书 / 单张纸」：平面页面 → 透视投影到桌面背景上，附带外框、中缝、单页真值（像素坐标，原点左上）。
struct BookScene {
    enum Background: String, CaseIterable, Sendable { case wood, darkDesk, lightDesk, fabric }
    enum Paper: Sendable { case white, cream }
    enum Content: Sendable {
        case text
        /// 全出血插画：天空渐变 + 雪山（高对比斜线山脊）+ 人物色块
        case mountain
        /// 双栏排版 + 一条贯穿正文的竖线（不应当被当成中缝）
        case twoColumnsWithRule
    }

    var width = 1200
    var height = 1600
    var background: Background = .wood
    var paper: Paper = .white
    /// 页面内容：单页时只用第一个；双页为左、右页
    var pages: [Content] = [.text, .text]
    /// 中缝阴影深度（0 = 平摊无阴影，0.5 = 很深）
    var gutterShadow: Double = 0.35
    /// 平面图里单页的宽高（像素）
    var pageSize = CGSize(width: 700, height: 1000)
    /// 外框四角（输出图像素，原点左上）：左上、右上、右下、左下
    var corners: [CGPoint] = []
    var seed: UInt64 = 1

    var isSpread: Bool { pages.count == 2 }

    /// 输出：照片、外框真值、中缝真值、左右页真值
    struct Rendered {
        var image: CGImage
        var outer: [CGPoint]
        var gutter: (top: CGPoint, bottom: CGPoint)?
        var leftPage: [CGPoint]?
        var rightPage: [CGPoint]?
        var size: CGSize { CGSize(width: image.width, height: image.height) }
    }

    func render() -> Rendered {
        let flatWidth = Int(pageSize.width) * pages.count, flatHeight = Int(pageSize.height)
        let flat = renderFlat(width: flatWidth, height: flatHeight)
        let size = CGSize(width: width, height: height)
        // CoreImage 原点在左下：把左上原点的真值翻过来
        func ci(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: size.height - p.y) }
        let projection = CIFilter.perspectiveTransform()
        projection.inputImage = CIImage(cgImage: flat)
        projection.topLeft = ci(corners[0]); projection.topRight = ci(corners[1])
        projection.bottomRight = ci(corners[2]); projection.bottomLeft = ci(corners[3])
        let extent = CGRect(origin: .zero, size: size)
        let desk = CIImage(cgImage: renderBackground()).cropped(to: extent)
        let photo = CIContext().createCGImage(projection.outputImage!.composited(over: desk), from: extent)!

        guard isSpread else { return Rendered(image: photo, outer: corners, gutter: nil, leftPage: nil, rightPage: nil) }
        let h = Homography(from: [CGPoint(x: 0, y: 0), CGPoint(x: flatWidth, y: 0),
                                  CGPoint(x: flatWidth, y: flatHeight), CGPoint(x: 0, y: flatHeight)], to: corners)!
        let gx = CGFloat(flatWidth) / 2
        let top = h.apply(CGPoint(x: gx, y: 0)), bottom = h.apply(CGPoint(x: gx, y: CGFloat(flatHeight)))
        return Rendered(image: photo, outer: corners, gutter: (top, bottom),
                        leftPage: [corners[0], top, bottom, corners[3]], rightPage: [top, corners[1], corners[2], bottom])
    }

    // MARK: - 平面页面

    private func renderFlat(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        // CGContext 原点在左下；下面统一按「从上往下的 y」画，换算一次
        ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
        let paperColor: (CGFloat, CGFloat, CGFloat) = paper == .white ? (0.96, 0.96, 0.95) : (0.95, 0.91, 0.82)
        var rng = SplitMix(seed: seed)
        let pw = CGFloat(width) / CGFloat(pages.count), ph = CGFloat(height)
        for (index, content) in pages.enumerated() {
            let x0 = CGFloat(index) * pw
            ctx.setFillColor(red: paperColor.0, green: paperColor.1, blue: paperColor.2, alpha: 1)
            ctx.fill(CGRect(x: x0, y: 0, width: pw, height: ph))
            switch content {
            case .text:
                drawText(ctx, in: CGRect(x: x0 + pw * 0.12, y: ph * 0.08, width: pw * 0.76, height: ph * 0.84), rng: &rng)
            case .twoColumnsWithRule:
                let col = pw * 0.36
                drawText(ctx, in: CGRect(x: x0 + pw * 0.1, y: ph * 0.1, width: col, height: ph * 0.8), rng: &rng)
                drawText(ctx, in: CGRect(x: x0 + pw * 0.54, y: ph * 0.1, width: col, height: ph * 0.8), rng: &rng)
                ctx.setFillColor(gray: 0.25, alpha: 1)
                ctx.fill(CGRect(x: x0 + pw * 0.495, y: ph * 0.1, width: 3, height: ph * 0.8))
            case .mountain:
                drawMountain(ctx, in: CGRect(x: x0, y: 0, width: pw, height: ph), rng: &rng)
            }
        }
        if isSpread, gutterShadow > 0 {
            // 中缝两侧的阴影：越靠近中缝越暗（书页弯进装订线）
            let gx = pw
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let dark = CGFloat(gutterShadow)
            let gradient = CGGradient(colorsSpace: space, colors: [
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: dark * 0.35),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: dark),
            ] as CFArray, locations: [0, 0.75, 1])!
            let band = pw * 0.12
            ctx.drawLinearGradient(gradient, start: CGPoint(x: gx - band, y: 0), end: CGPoint(x: gx, y: 0), options: [])
            ctx.drawLinearGradient(gradient, start: CGPoint(x: gx + band, y: 0), end: CGPoint(x: gx, y: 0), options: [])
        }
        return ctx.makeImage()!
    }

    private func drawText(_ ctx: CGContext, in rect: CGRect, rng: inout SplitMix) {
        ctx.setFillColor(gray: 0.12, alpha: 1)
        var y = rect.minY
        let lineHeight = rect.height / 34
        while y + lineHeight <= rect.maxY {
            var x = rect.minX
            let end = rect.minX + rect.width * CGFloat(0.55 + 0.45 * rng.unit())
            while x < end {
                let glyph = lineHeight * CGFloat(0.45 + 0.4 * rng.unit())
                ctx.fill(CGRect(x: x, y: y + lineHeight * 0.2, width: glyph, height: lineHeight * 0.55))
                x += glyph + lineHeight * 0.18
            }
            y += lineHeight * (rng.unit() < 0.1 ? 2 : 1)
        }
    }

    private func drawMountain(_ ctx: CGContext, in rect: CGRect, rng: inout SplitMix) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let sky = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0.35, green: 0.55, blue: 0.85, alpha: 1),
                                                          CGColor(srgbRed: 0.75, green: 0.85, blue: 0.95, alpha: 1)] as CFArray,
                             locations: [0, 1])!
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawLinearGradient(sky, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        // 雪山：深色岩石 + 白色雪坡，山脊是很长的高对比斜线（系统相机会被这种线吸走）
        func poly(_ pts: [CGPoint], _ color: CGColor) {
            ctx.setFillColor(color)
            ctx.beginPath(); ctx.addLines(between: pts); ctx.closePath(); ctx.fillPath()
        }
        let w = rect.width, h = rect.height, x0 = rect.minX
        poly([CGPoint(x: x0 - 0.1 * w, y: h), CGPoint(x: x0 + 0.45 * w, y: 0.18 * h), CGPoint(x: x0 + 1.1 * w, y: h)],
             CGColor(srgbRed: 0.25, green: 0.24, blue: 0.27, alpha: 1))
        poly([CGPoint(x: x0 + 0.45 * w, y: 0.18 * h), CGPoint(x: x0 + 0.95 * w, y: 0.75 * h), CGPoint(x: x0 + 0.2 * w, y: 0.9 * h)],
             CGColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1))
        poly([CGPoint(x: x0, y: 0.62 * h), CGPoint(x: x0 + 0.6 * w, y: h), CGPoint(x: x0, y: h)],
             CGColor(srgbRed: 0.92, green: 0.93, blue: 0.96, alpha: 1))
        // 人物 / 绳子：竖直的深色细线和色块
        ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.35, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: x0 + 0.55 * w, y: 0.45 * h, width: 0.08 * w, height: 0.16 * h))
        ctx.setFillColor(gray: 0.15, alpha: 1)
        ctx.fill(CGRect(x: x0 + 0.3 * w, y: 0, width: 4, height: h))
        ctx.restoreGState()
    }

    // MARK: - 背景

    private func renderBackground() -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        var rng = SplitMix(seed: seed &+ 99)
        let W = CGFloat(width), H = CGFloat(height)
        switch background {
        case .wood, .darkDesk, .lightDesk:
            let base: (CGFloat, CGFloat, CGFloat) = background == .wood ? (0.50, 0.30, 0.14)
                : background == .darkDesk ? (0.16, 0.15, 0.15) : (0.78, 0.70, 0.58)
            ctx.setFillColor(red: base.0, green: base.1, blue: base.2, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            // 木纹 / 桌面纹理：细的横向条带
            var y: CGFloat = 0
            while y < H {
                let v = CGFloat(rng.unit() * 0.12 - 0.06)
                ctx.setFillColor(red: base.0 + v, green: base.1 + v * 0.8, blue: base.2 + v * 0.6, alpha: 1)
                let band = CGFloat(2 + rng.unit() * 10)
                ctx.fill(CGRect(x: 0, y: y, width: W, height: band))
                y += band
            }
        case .fabric:
            ctx.setFillColor(red: 0.30, green: 0.48, blue: 0.52, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            ctx.setStrokeColor(red: 0.45, green: 0.65, blue: 0.68, alpha: 1)
            ctx.setLineWidth(6)
            var d: CGFloat = -H
            while d < W + H {
                ctx.strokeLineSegments(between: [CGPoint(x: d, y: 0), CGPoint(x: d + H, y: H)])
                ctx.strokeLineSegments(between: [CGPoint(x: d + H, y: 0), CGPoint(x: d, y: H)])
                d += 90
            }
        }
        return ctx.makeImage()!
    }
}

/// 可复现的伪随机数
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

enum QuadMetrics {
    /// 归一化检测结果 vs 像素真值（原点左上），最大角误差 / 对角线
    static func error(_ quad: DocumentQuad, _ truth: [CGPoint], size: CGSize) -> Double {
        let diag = hypot(Double(size.width), Double(size.height))
        return zip(quad.corners, truth).map { q, t in
            hypot(Double(q.x * size.width - t.x), Double((1 - q.y) * size.height - t.y)) / diag
        }.max() ?? 1
    }

    static func gutterError(_ line: GutterLine, _ truth: (top: CGPoint, bottom: CGPoint), size: CGSize) -> Double {
        max(abs(Double(line.top.x * size.width - truth.top.x)), abs(Double(line.bottom.x * size.width - truth.bottom.x)))
            / Double(size.width)
    }
}
