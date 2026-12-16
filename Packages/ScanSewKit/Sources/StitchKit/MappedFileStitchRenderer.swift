import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SharedKit

/// 超长图渲染器（M1-4）：画布放在内存映射的临时文件里，不占用 App 的匿名内存。
///
/// 1179 宽 × 100 屏约 7.5 亿字节，直接在内存里建画布会被系统杀掉。这里的做法是：
/// - 在 `scratchDirectory` 建一个与画布等大的临时文件，`mmap(MAP_SHARED)` 后交给 CGContext 当位图缓冲；
/// - 逐段绘制，每画完一段就 `msync` 写回文件，再用 `madvise(MADV_DONTNEED)` 释放这段页面；
/// - 编码时 ImageIO 按需读取页面，系统可以随时把干净的文件页换出。
/// 同一时间内存里只有一张源图（约 12 MB）加上编码器的工作缓冲。
///
/// 限制：JPEG 最大边长 65535 像素，超出时抛出 `StitchError.outputTooLarge`，界面应提示改用 PNG/HEIC 或切片导出。
public struct MappedFileStitchRenderer: StitchRendering {
    public var scratchDirectory: URL

    public init(scratchDirectory: URL = FileManager.default.temporaryDirectory) {
        self.scratchDirectory = scratchDirectory
    }

    /// 内存渲染（预览、小图），与 `CoreGraphicsStitchRenderer` 相同。
    public func render(_ plan: StitchPlan, source: any StitchImageSource) throws -> CGImage {
        try CoreGraphicsStitchRenderer().render(plan, source: source)
    }

    public func render(_ plan: StitchPlan, source: any StitchImageSource, to url: URL, format: ImageFormat) throws {
        try render(plan, source: source, to: url, format: format, frame: .plain)
    }

    public func render(_ plan: StitchPlan, source: any StitchImageSource, to url: URL, format: ImageFormat,
                       frame: ScreenshotFrame) throws {
        let layout = frame.layout(for: plan.canvasSize)
        let width = Int(layout.size.width)
        let height = Int(layout.size.height)
        guard width > 0, height > 0 else { throw StitchError.renderFailed }
        if format == .jpeg, max(width, height) > 65_535 { throw StitchError.outputTooLarge(pixels: width * height) }

        let bytesPerRow = width * 4
        let byteCount = bytesPerRow * height
        let canvas = try MappedCanvas(directory: scratchDirectory, byteCount: byteCount)
        defer { canvas.close() }

        guard let context = CGContext(
            data: canvas.pointer, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw StitchError.renderFailed }

        if frame != .plain {
            // Limit dirty mapped pages even for a very long screenshot.
            for start in stride(from: 0, to: height, by: 2048) {
                try Task.checkCancellation()
                let count = min(2048, height - start)
                context.saveGState()
                context.clip(to: CGRect(x: 0, y: height - start - count, width: width, height: count))
                layout.draw(in: context)
                context.restoreGState()
                canvas.flush(offset: start * bytesPerRow, length: count * bytesPerRow)
            }
            context.translateBy(x: layout.side, y: layout.bottom)
        }
        // CGContext 的内存第 0 行是画布最上面一行，所以画布第 y 行在内存里的位置就是 y * bytesPerRow
        try StitchCompositor.draw(plan, source: source, into: context) { rows in
            canvas.flush(offset: (Int(layout.top) + rows.lowerBound) * bytesPerRow, length: rows.count * bytesPerRow)
        }

        let releaseNothing: CGDataProviderReleaseDataCallback = { _, _, _ in }
        guard let provider = CGDataProvider(dataInfo: nil, data: canvas.pointer, size: byteCount, releaseData: releaseNothing),
              let image = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              )
        else { throw StitchError.renderFailed }
        try ImageFile.write(image, to: url, format: format)
    }
}

/// 映射到临时文件的一块内存。关闭时解除映射并删除文件。
final class MappedCanvas {
    let pointer: UnsafeMutableRawPointer
    let byteCount: Int
    private let descriptor: Int32
    private let url: URL

    init(directory: URL, byteCount: Int) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appending(path: "scansew-canvas-\(UUID().uuidString).raw")
        descriptor = open(url.path(percentEncoded: false), O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard descriptor >= 0 else { throw StitchError.renderFailed }
        guard ftruncate(descriptor, off_t(byteCount)) == 0,
              let mapped = mmap(nil, byteCount, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0),
              mapped != MAP_FAILED
        else {
            Darwin.close(descriptor)
            try? FileManager.default.removeItem(at: url)
            throw StitchError.renderFailed
        }
        pointer = mapped
        self.byteCount = byteCount
    }

    /// 把一段写回文件并释放对应页面（按页对齐）。
    func flush(offset: Int, length: Int) {
        let page = Int(getpagesize())
        let start = offset / page * page
        let end = min(byteCount, (offset + length + page - 1) / page * page)
        guard end > start else { return }
        msync(pointer + start, end - start, MS_SYNC)
        madvise(pointer + start, end - start, MADV_DONTNEED)
    }

    func close() {
        munmap(pointer, byteCount)
        Darwin.close(descriptor)
        try? FileManager.default.removeItem(at: url)
    }
}
