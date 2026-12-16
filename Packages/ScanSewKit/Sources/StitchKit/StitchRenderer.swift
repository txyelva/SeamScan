import CoreGraphics
import Foundation
import SharedKit

/// 按方案把各段贴到画布上。
public protocol StitchRendering: Sendable {
    func render(_ plan: StitchPlan, source: any StitchImageSource) throws -> CGImage
    /// 直接写文件。超长图应当边读边写，不在内存里拼出整张图（任务卡 M1-4）。
    func render(_ plan: StitchPlan, source: any StitchImageSource, to url: URL, format: ImageFormat) throws
}

extension StitchRendering {
    /// 默认做法：先在内存里渲染整张图再写出。适合普通长度；超长图由 M1-4 换成分块写出。
    public func render(_ plan: StitchPlan, source: any StitchImageSource, to url: URL, format: ImageFormat) throws {
        let image = try render(plan, source: source)
        try ImageFile.write(image, to: url, format: format)
    }
}

/// 基础实现：CoreGraphics 内存画布。已实现，供测试与预览使用。
public struct CoreGraphicsStitchRenderer: StitchRendering {
    public init() {}

    public func render(_ plan: StitchPlan, source: any StitchImageSource) throws -> CGImage {
        let width = Int(plan.canvasSize.width)
        let height = Int(plan.canvasSize.height)
        guard width > 0, height > 0,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { throw StitchError.renderFailed }
        try StitchCompositor.draw(plan, source: source, into: context)
        guard let image = context.makeImage() else { throw StitchError.renderFailed }
        return image
    }
}

/// 两个渲染器共用的绘制顺序（逐像素一致）：先按顺序画各拼接段，再画侧栏贴片。
/// 每画完画布的一段行就调用 `drawn`（超长图渲染器借此写回文件、释放页面）。
enum StitchCompositor {
    /// 贯通填充每次最多画这么多行，画完一块就交给 `drawn`，超长图不会一次弄脏整条侧栏的页面
    static let repeatChunk = 1024

    static func draw(
        _ plan: StitchPlan, source: any StitchImageSource, into context: CGContext,
        drawn: (_ rows: Range<Int>) -> Void = { _ in }
    ) throws {
        let height = Int(plan.canvasSize.height)
        let source = AlignedImageSource.wrap(source, geometry: plan.inputGeometry)
        var cachedIndex = -1
        var cachedImage: CGImage?
        func image(_ index: Int) throws -> CGImage? {
            if index != cachedIndex {
                cachedImage = nil // 先释放上一张再读下一张，峰值只有一张源图
                cachedImage = try source.image(at: index)
                cachedIndex = index
            }
            return cachedImage
        }
        for segment in plan.segments {
            try autoreleasepool {
                guard let piece = try image(segment.sourceIndex)?.cropping(to: segment.sourceRect) else {
                    throw StitchError.renderFailed
                }
                let segmentHeight = Int(segment.sourceRect.height)
                // CGContext 的 y 轴向上，需要翻转
                let flippedY = height - segment.destinationY - segmentHeight
                context.draw(piece, in: CGRect(x: 0, y: flippedY, width: piece.width, height: piece.height))
                drawn(segment.destinationY..<(segment.destinationY + segmentHeight))
            }
        }
        guard !plan.railPatches.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.interpolationQuality = .none
        for patch in plan.railPatches {
            try autoreleasepool {
                guard let piece = try image(patch.sourceIndex)?.cropping(to: patch.sourceRect) else {
                    throw StitchError.renderFailed
                }
                let chunk = patch.kind == .repeatRow ? repeatChunk : max(patch.height, 1)
                var top = patch.destinationY
                while top < patch.destinationY + patch.height {
                    let rows = min(chunk, patch.destinationY + patch.height - top)
                    let flippedY = height - top - rows
                    if patch.kind == .copy {
                        context.draw(piece, in: CGRect(x: patch.destinationX, y: flippedY, width: piece.width, height: piece.height))
                    } else {
                        context.draw(piece, in: CGRect(x: patch.destinationX, y: flippedY, width: piece.width, height: rows))
                    }
                    drawn(top..<(top + rows))
                    top += rows
                }
            }
        }
    }
}
