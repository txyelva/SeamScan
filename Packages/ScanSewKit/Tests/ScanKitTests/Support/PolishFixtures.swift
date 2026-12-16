import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ScanKit

/// 用户 2026-12-08 Build 6/7 真机审片截图（iPhone 13 Pro Max，平装书；本机
/// `build/user-fixtures/book-polish-20261208/seamscan-review/`，不入库）。目录不存在时相关测试跳过。
///
/// 截图 1284×2778，是审片页（已套「扫描件」滤镜）的屏幕截图：测试先裁出页面图像区域（坐标是原截图像素，原点左上）。
/// rev-02 / rev-05 / rev-06 截于左右翻页途中，页面有一侧被屏幕切掉。
enum PolishFixtures {
    struct Sample: Sendable {
        var name: String
        var file: String
        var crop: CGRect
        /// 人工核对的问题（报告用）
        var issues: String
        /// 正文 / 框线可测倾角（插画、竖排少字页可能测不出）
        var expectsSkew: Bool
    }

    static let samples: [Sample] = [
        Sample(name: "rev-01", file: "rev-01-cover-finger-edges.png", crop: CGRect(x: 50, y: 585, width: 1186, height: 1695),
               issues: "封面：左侧大拇指、四角蓝格子床单", expectsSkew: false),
        Sample(name: "rev-02", file: "rev-02-bio-slanted-finger.png", crop: CGRect(x: 0, y: 635, width: 1141, height: 1595),
               issues: "作者简介：文字右上斜、底部拇指、右上角床单", expectsSkew: true),
        Sample(name: "rev-03", file: "rev-03-titlepage-corner.png", crop: CGRect(x: 110, y: 584, width: 1064, height: 1696),
               issues: "扉页红框：左上角床单楔块、右侧暗边与邻页", expectsSkew: true),
        Sample(name: "rev-04", file: "rev-04-copyright-slanted-thumb.png", crop: CGRect(x: 77, y: 585, width: 1088, height: 1695),
               issues: "版权页：文字右上斜约 4°–5°、左侧邻页残字、底部床单边、右下拇指", expectsSkew: true),
        Sample(name: "rev-05", file: "rev-05-toc-edges.png", crop: CGRect(x: 0, y: 584, width: 511, height: 1696),
               issues: "古画 / 竖排说明页：四角床单、右侧邻页花边", expectsSkew: true),
        Sample(name: "rev-06", file: "rev-06-lineart-slanted-corner.png", crop: CGRect(x: 0, y: 584, width: 1021, height: 1696),
               issues: "线稿插画：整体倾斜、顶部斜床单、右侧邻页花边", expectsSkew: false),
    ]

    static let root: URL? = {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["SCANSEW_POLISH_FIXTURES"], fm.fileExists(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<12 {
            let candidate = dir.appending(path: "build/user-fixtures/book-polish-20261208")
            if fm.fileExists(atPath: candidate.appending(path: "seamscan-review/rev-04-copyright-slanted-thumb.png").path) {
                return candidate
            }
            dir.deleteLastPathComponent()
        }
        return nil
    }()

    static var available: Bool { root != nil }

    /// 验收材料输出目录（主仓库 build/verification/book-page-polish）
    static var outputDirectory: URL? {
        guard let root else { return nil }
        let dir = root.deletingLastPathComponent().deletingLastPathComponent().appending(path: "verification/book-page-polish")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func image(_ sample: Sample) throws -> CGImage {
        let url = try #require(root).appending(path: "seamscan-review/\(sample.file)")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let full = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try #require(full.cropping(to: sample.crop))
    }

    static func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.88) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// 改前 / 改后并排（同一高度），上方写标题
    static func compare(_ before: CGImage, _ after: CGImage, title: String, height: Int = 1200) -> CGImage? {
        let label = 64, gap = 24, pad = 24
        func width(_ image: CGImage) -> Int { Int(Double(image.width) * Double(height) / Double(image.height)) }
        let wa = width(before), wb = width(after)
        let total = pad * 2 + wa + gap + wb
        let totalHeight = label + height + pad * 2 + 40
        guard let context = CGContext(data: nil, width: total, height: totalHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 0.16, green: 0.17, blue: 0.20, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: total, height: totalHeight))
        context.interpolationQuality = .high
        context.draw(before, in: CGRect(x: pad, y: pad + 40, width: wa, height: height))
        context.draw(after, in: CGRect(x: pad + wa + gap, y: pad + 40, width: wb, height: height))
        draw(title, in: context, at: CGPoint(x: pad, y: totalHeight - 48), size: 30)
        draw("改前", in: context, at: CGPoint(x: pad, y: 18), size: 26)
        draw("改后", in: context, at: CGPoint(x: pad + wa + gap, y: 18), size: 26)
        return context.makeImage()
    }

    /// 多张图纵向排成一张总览
    static func stack(_ images: [CGImage], width: Int = 2400) -> CGImage? {
        let scaled = images.map { (image: $0, height: Int(Double($0.height) * Double(width) / Double($0.width))) }
        let total = scaled.reduce(0) { $0 + $1.height }
        guard let context = CGContext(data: nil, width: width, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        var y = total
        for item in scaled {
            y -= item.height
            context.draw(item.image, in: CGRect(x: 0, y: y, width: width, height: item.height))
        }
        return context.makeImage()
    }

    /// 两两并排
    static func grid(_ images: [CGImage], columns: Int, cellWidth: Int, maxCellHeight: Int = 1000) -> CGImage? {
        let rows = (images.count + columns - 1) / columns
        let scales = images.map { min(Double(cellWidth) / Double($0.width), Double(maxCellHeight) / Double($0.height)) }
        let widths = zip(images, scales).map { Int(Double($0.width) * $1) }
        let heights = zip(images, scales).map { Int(Double($0.height) * $1) }
        var rowHeights = [Int](repeating: 0, count: rows)
        for (i, h) in heights.enumerated() { rowHeights[i / columns] = max(rowHeights[i / columns], h) }
        let total = rowHeights.reduce(0, +)
        guard let context = CGContext(data: nil, width: cellWidth * columns, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 0.16, green: 0.17, blue: 0.20, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: cellWidth * columns, height: total))
        context.interpolationQuality = .high
        var top = total
        for row in 0..<rows {
            top -= rowHeights[row]
            for column in 0..<columns {
                let i = row * columns + column
                guard i < images.count else { continue }
                context.draw(images[i], in: CGRect(x: column * cellWidth, y: top + rowHeights[row] - heights[i],
                                                   width: widths[i], height: heights[i]))
            }
        }
        return context.makeImage()
    }

    static func draw(_ text: String, in context: CGContext, at point: CGPoint, size: CGFloat) {
        PolishSynth.typesetting.lock()
        defer { PolishSynth.typesetting.unlock() }
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = point
        CTLineDraw(line, context)
    }
}
