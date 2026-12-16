import CoreGraphics
import CoreText
import Foundation
@testable import ScanKit

/// 合成书页：Core Text 排的汉字正文（无字距的方块字），可旋转、横向压扁、加梯形透视，可加手指、床单角、邻页残字。
enum PolishSynth {
    static let text = "天刚亮时我沿着堤岸走到观测站昨夜的雨把石阶洗得发亮河水在桥洞下留下一道浅浅的印子我把刻度和时间记在纸上又翻到前一天的记录两行数字之间只差一指远处的小船慢慢穿过晨雾芦苇间响起清脆的鸟鸣回程时阳光正好照在小屋"

    struct Options {
        var width = 1000
        var height = 1400
        var lines = 22
        var fontSize: CGFloat = 34
        var shortLines = false
        var frame = false
        /// 竖排（从右往左一列列排）
        var vertical = false
        /// 正文里换成绿色的字（行, 第几个字），测文字框换算用
        var markers: [(row: Int, column: Int)] = []
        var paper = (r: 0.97, g: 0.95, b: 0.90)
    }

    /// CoreText 同时在多个线程首次排汉字时会卡在字体服务上：合成页一次只排一张
    static let typesetting = NSLock()

    /// 平整、端正的页面
    static func flat(_ o: Options = Options()) -> CGImage {
        typesetting.lock()
        defer { typesetting.unlock() }
        let ctx = CGContext(data: nil, width: o.width, height: o.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(red: o.paper.r, green: o.paper.g, blue: o.paper.b, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: o.width, height: o.height))
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, o.fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.08, alpha: 1),
        ]
        let chars = Array(text)
        let perLine = Int((CGFloat(o.width) * 0.76) / o.fontSize)
        let pitch = o.fontSize * 1.65
        let top = CGFloat(o.height) * 0.1
        if o.vertical {
            let perColumn = Int((CGFloat(o.height) * 0.76) / o.fontSize)
            for column in 0..<o.lines {
                let x = CGFloat(o.width) * 0.88 - o.fontSize - CGFloat(column) * pitch
                guard x > CGFloat(o.width) * 0.08 else { break }
                let count = o.shortLines ? [perColumn, perColumn / 3, perColumn / 2][column % 3] : perColumn
                for k in 0..<count {
                    let ch = String(chars[(column * 5 + k) % chars.count])
                    let line = CTLineCreateWithAttributedString(NSAttributedString(string: ch, attributes: attributes))
                    ctx.textPosition = CGPoint(x: x, y: CGFloat(o.height) - top - CGFloat(k + 1) * o.fontSize)
                    CTLineDraw(line, ctx)
                }
            }
            return ctx.makeImage()!
        }
        for row in 0..<o.lines {
            let count = o.shortLines ? [perLine, perLine / 3, perLine / 2, perLine / 4][row % 4] : perLine
            let start = (row * 7) % chars.count
            let marked = Set(o.markers.filter { $0.row == row && $0.column < count }.map(\.column))
            let string = String((0..<count).map { marked.contains($0) ? "　" : chars[(start + $0) % chars.count] })
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
            let origin = CGPoint(x: CGFloat(o.width) * 0.12, y: CGFloat(o.height) - top - CGFloat(row) * pitch)
            ctx.textPosition = origin
            CTLineDraw(line, ctx)
            for column in marked {
                let green: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.05, green: 0.6, blue: 0.1, alpha: 1),
                ]
                let glyph = CTLineCreateWithAttributedString(NSAttributedString(string: "国", attributes: green))
                ctx.textPosition = CGPoint(x: origin.x + CGFloat(column) * o.fontSize, y: origin.y)
                CTLineDraw(glyph, ctx)
            }
        }
        if o.frame {
            ctx.setStrokeColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1)
            ctx.setLineWidth(6)
            ctx.stroke(CGRect(x: CGFloat(o.width) * 0.08, y: CGFloat(o.height) * 0.06,
                              width: CGFloat(o.width) * 0.84, height: CGFloat(o.height) * 0.88))
        }
        return ctx.makeImage()!
    }

    /// 端正页面经过 旋转 angle（度，正 = 文字往右下斜）、横向缩放 squash 后，放在同样大小的画布上（四周补纸色）
    static func page(angle: Double, squash: Double, keystone: Double = 0, curve: Double = 0, _ o: Options = Options()) -> CGImage {
        let flat = curve == 0 ? flat(o) : curved(flat(o), amplitude: curve, paper: o.paper)
        let w = o.width, h = o.height
        // 原页 → 输出：先横向缩放，再绕中心旋转，再梯形（上边按 keystone 收窄）
        let cx = Double(w) / 2, cy = Double(h) / 2
        let rad = angle * Double.pi / 180
        func forward(_ x: Double, _ y: Double) -> (Double, Double) {
            var px = (x - cx) * squash, py = y - cy
            let k = 1 - keystone * (0.5 - y / Double(h))   // 上窄下宽
            px *= k
            return (cx + px * cos(rad) - py * sin(rad), cy + px * sin(rad) + py * cos(rad))
        }
        let src = [(0.0, 0.0), (Double(w), 0), (Double(w), Double(h)), (0, Double(h))]
        let dst = src.map { forward($0.0, $0.1) }
        let t = PageTransform.mapping(from: src, to: dst)!
        let raster = PageRaster(flat)!
        let warped = raster.warped(inverse: t.inverse!, width: w, height: h)
        var pixels = warped.raster.pixels
        for i in 0..<(w * h) where warped.valid[i] == 0 {
            pixels[i * 4] = UInt8(o.paper.r * 255); pixels[i * 4 + 1] = UInt8(o.paper.g * 255); pixels[i * 4 + 2] = UInt8(o.paper.b * 255)
        }
        return PageRaster(width: w, height: h, pixels: pixels).makeImage()!
    }

    /// 书页弯曲：每一列整体下移 amplitude·(1 − ((x − cx)/cx)²)（中间最低，像摊开的书页）
    static func curved(_ image: CGImage, amplitude: Double, paper: (r: Double, g: Double, b: Double)) -> CGImage {
        let raster = PageRaster(image)!
        let w = raster.width, h = raster.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let cx = Double(w) / 2
        for x in 0..<w {
            let u = (Double(x) - cx) / cx
            let dy = amplitude * (1 - u * u)
            for y in 0..<h {
                let o = (y * w + x) * 4
                let sy = Double(y) - dy
                guard sy >= 0, sy <= Double(h - 1) else {
                    pixels[o] = UInt8(paper.r * 255); pixels[o + 1] = UInt8(paper.g * 255); pixels[o + 2] = UInt8(paper.b * 255)
                    continue
                }
                let y0 = Int(sy), y1 = min(h - 1, y0 + 1), t = sy - Double(y0)
                for c in 0..<3 {
                    let a = Double(raster.pixels[(y0 * w + x) * 4 + c]), b = Double(raster.pixels[(y1 * w + x) * 4 + c])
                    pixels[o + c] = UInt8((a + (b - a) * t).rounded())
                }
            }
        }
        return PageRaster(width: w, height: h, pixels: pixels).makeImage()!
    }

    static func draw(on image: CGImage, _ body: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        body(ctx)
        return ctx.makeImage()!
    }
}
