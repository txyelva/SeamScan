import CoreGraphics
import Foundation
import SharedKit
import StitchKit

/// 从现有拼接方案取一段画布，裁剪和贴放坐标仍使用原图像素。
public nonisolated enum StitchCanvasRegion {
    public static func plan(_ plan: StitchPlan, rows: Range<Int>) -> StitchPlan {
        StitchPlanRegion.rows(rows, of: plan)
    }

    public static func render(_ plan: StitchPlan, width: Int, loadImage: (Int) throws -> CGImage) throws -> CGImage {
        let scale = Double(width) / plan.canvasSize.width
        let height = max(1, Int((plan.canvasSize.height * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw StitchError.renderFailed }
        context.interpolationQuality = .medium
        let scaleY = Double(height) / plan.canvasSize.height
        for segment in plan.segments {
            try Task.checkCancellation()
            let image = try loadImage(segment.sourceIndex)
            guard let piece = image.cropping(to: segment.sourceRect) else { throw StitchError.renderFailed }
            let start = (Double(segment.destinationY) * scaleY).rounded()
            let end = (Double(segment.destinationY + piece.height) * scaleY).rounded()
            context.draw(piece, in: CGRect(x: 0, y: Double(height) - end, width: Double(width), height: end - start))
        }
        // 单份侧栏：画完各段后把侧栏列换成首尾两段 + 中间贯通（与导出的绘制顺序相同）
        let scaleX = Double(width) / plan.canvasSize.width
        for patch in plan.railPatches {
            try Task.checkCancellation()
            let image = try loadImage(patch.sourceIndex)
            guard let piece = image.cropping(to: patch.sourceRect) else { throw StitchError.renderFailed }
            let left = (Double(patch.destinationX) * scaleX).rounded()
            let right = (Double(patch.destinationX + Int(patch.sourceRect.width)) * scaleX).rounded()
            let start = (Double(patch.destinationY) * scaleY).rounded()
            let end = (Double(patch.destinationY + patch.height) * scaleY).rounded()
            guard right > left, end > start else { continue }
            context.draw(piece, in: CGRect(x: left, y: Double(height) - end, width: right - left, height: end - start))
        }
        guard let preview = context.makeImage() else { throw StitchError.renderFailed }
        return preview
    }
}

public nonisolated final class StitchWorkspace: Sendable {
    public let url: URL

    public init() throws {
        url = try AppGroup.url(for: .exports).appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}
