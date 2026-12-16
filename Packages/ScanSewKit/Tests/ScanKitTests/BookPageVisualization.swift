import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ScanKit

/// 生成真实书页的检测对比图（旧版 `VisionDocumentDetector` vs 新版单页 / 双页 + 中缝）。
/// 只在设置了 `SCANSEW_BOOK_VIS_DIR`（输出目录）并且本机样本存在时运行：
/// `SCANSEW_BOOK_VIS_DIR=… swift test --package-path Packages/ScanSewKit --filter BookPageVisualization`
@Suite("真实书页检测对比图", .enabled(if: BookFixtures.available && ProcessInfo.processInfo.environment["SCANSEW_BOOK_VIS_DIR"] != nil))
struct BookPageVisualization {
    @Test func renderComparison() async throws {
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SCANSEW_BOOK_VIS_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var rows: [CGImage] = []
        var lines: [String] = ["| 帧 | 旧版角误差 | 新·单页角误差 | 新·双页外框误差 | 新·中缝误差 |", "|---|---|---|---|---|"]
        for frame in BookFixtures.frames {
            let image = try BookFixtures.image(frame)
            let size = CGSize(width: image.width, height: image.height)
            let old = try await VisionDocumentDetector().detectQuad(in: image)
            let single = BookPageDetector().detect(image, mode: .singlePage)
            let spread = BookPageDetector().detect(image, mode: .bookSpread)
            func fmt(_ v: Double?) -> String { v.map { String(format: "%.1f%%", $0 * 100) } ?? "—" }
            let oldError = old.map { BookFixtures.cornerError($0, frame.single, size: size) }
            let singleError = BookFixtures.cornerError(single.quad, frame.single, size: size)
            let spreadError = frame.spread.map { BookFixtures.cornerError(spread.quad, $0, size: size) }
            let gutterError: Double? = frame.gutter.flatMap { truth in spread.gutter.map { BookFixtures.gutterError($0, truth, size: size) } }
            lines.append("| \(frame.name) | \(old == nil ? "未找到" : fmt(oldError)) | \(fmt(singleError)) | \(fmt(spreadError)) | \(fmt(gutterError)) |")

            let panels = [
                panel(image, title: "旧版 DocumentDetector", quads: old.map { [($0, Color.orange)] } ?? [], gutter: nil,
                      note: old == nil ? "未找到" : "误差 \(fmt(oldError))", truth: frame.single),
                panel(image, title: "新·单页", quads: [(single.quad, .green)], gutter: single.gutter,
                      note: "误差 \(fmt(singleError)) · \(single.isBookPage ? "中缝为页边" : "整页")", truth: frame.single),
                panel(image, title: "新·书籍双页", quads: [(spread.quad, .cyan)], gutter: spread.gutter,
                      note: spread.gutter == nil ? "未认准中缝" : "中缝误差 \(fmt(gutterError))", truth: frame.spread),
            ]
            let row = hstack(panels)
            try write(row, to: output.appending(path: "\(frame.name)-compare.jpg"))
            rows.append(row)
        }
        try write(vstack(rows), to: output.appending(path: "real-book-compare.jpg"))
        try (lines.joined(separator: "\n") + "\n").write(to: output.appending(path: "real-book-metrics.md"), atomically: true, encoding: .utf8)
        print(lines.joined(separator: "\n"))
    }

    enum Color {
        case orange, green, cyan, truth
        var cg: CGColor {
            switch self {
            case .orange: CGColor(srgbRed: 1, green: 0.45, blue: 0.1, alpha: 1)
            case .green: CGColor(srgbRed: 0.2, green: 0.95, blue: 0.35, alpha: 1)
            case .cyan: CGColor(srgbRed: 0.2, green: 0.8, blue: 1, alpha: 1)
            case .truth: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85)
            }
        }
    }

    private func panel(_ image: CGImage, title: String, quads: [(DocumentQuad, Color)], gutter: GutterLine?,
                       note: String, truth: [CGPoint]?) -> CGImage {
        let scale = 480.0 / Double(image.width)
        let w = 480, ih = Int(Double(image.height) * scale), h = ih + 70
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.04, green: 0.04, blue: 0.07, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: ih))
        // 归一化（原点左下）→ 面板坐标（CG 原点左下，图片在底部）
        func p(_ n: CGPoint) -> CGPoint { CGPoint(x: n.x * CGFloat(w), y: n.y * CGFloat(ih)) }
        if let truth {
            ctx.setStrokeColor(Color.truth.cg); ctx.setLineWidth(1.5); ctx.setLineDash(phase: 0, lengths: [6, 5])
            let pts = truth.map { CGPoint(x: $0.x * scale, y: Double(ih) - $0.y * scale) }
            ctx.addLines(between: pts + [pts[0]]); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
        for (quad, color) in quads {
            ctx.setStrokeColor(color.cg); ctx.setLineWidth(4)
            let pts = quad.corners.map(p)
            ctx.addLines(between: pts + [pts[0]]); ctx.strokePath()
        }
        if let gutter {
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.85, blue: 0.1, alpha: 1)); ctx.setLineWidth(4)
            ctx.addLines(between: [p(gutter.top), p(gutter.bottom)]); ctx.strokePath()
        }
        text(ctx, title, at: CGPoint(x: 12, y: ih + 40), size: 20, bold: true)
        text(ctx, note, at: CGPoint(x: 12, y: ih + 12), size: 16, bold: false)
        return ctx.makeImage()!
    }

    private func text(_ ctx: CGContext, _ string: String, at point: CGPoint, size: CGFloat, bold: Bool) {
        let font = CTFontCreateWithName((bold ? "PingFangSC-Semibold" : "PingFangSC-Regular") as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        ctx.textPosition = point
        CTLineDraw(line, ctx)
    }

    private func hstack(_ images: [CGImage]) -> CGImage {
        let gap = 12
        let w = images.map(\.width).reduce(0, +) + gap * (images.count - 1), h = images.map(\.height).max()!
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.04, green: 0.04, blue: 0.07, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var x = 0
        for image in images {
            ctx.draw(image, in: CGRect(x: x, y: h - image.height, width: image.width, height: image.height))
            x += image.width + gap
        }
        return ctx.makeImage()!
    }

    private func vstack(_ images: [CGImage]) -> CGImage {
        let gap = 16
        let w = images.map(\.width).max()!, h = images.map(\.height).reduce(0, +) + gap * (images.count - 1)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.04, green: 0.04, blue: 0.07, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var y = h
        for image in images {
            y -= image.height
            ctx.draw(image, in: CGRect(x: 0, y: y, width: image.width, height: image.height))
            y -= gap
        }
        return ctx.makeImage()!
    }

    private func write(_ image: CGImage, to url: URL) throws {
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
    }
}
