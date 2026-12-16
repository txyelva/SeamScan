import CoreGraphics
import Foundation
import ImageIO
import SharedKit

/// 拼接的图片来源。按需读取，避免 300 张截图同时驻留内存。
public protocol StitchImageSource: Sendable {
    var count: Int { get }
    /// 不解码整张图就能拿到尺寸（像素）。
    func pixelSize(at index: Int) throws -> CGSize
    /// 原尺寸图片，渲染时使用。
    func image(at index: Int) throws -> CGImage
    func fullResolutionAnalysisImage(at index: Int) throws -> CGImage
    /// 缩小后的图片，重叠检测时使用。宽度等于 `width`，高度按比例。
    func analysisImage(at index: Int, width: Int) throws -> CGImage
}

public extension StitchImageSource {
    func fullResolutionAnalysisImage(at index: Int) throws -> CGImage { try image(at: index) }
}

/// 内存里的图片，主要给单元测试和小批量使用。
public struct InMemoryImageSource: StitchImageSource, @unchecked Sendable {
    public let images: [CGImage]

    public init(_ images: [CGImage]) { self.images = images }

    public var count: Int { images.count }

    public func pixelSize(at index: Int) throws -> CGSize {
        CGSize(width: images[index].width, height: images[index].height)
    }

    public func image(at index: Int) throws -> CGImage { images[index] }

    public func analysisImage(at index: Int, width: Int) throws -> CGImage {
        let image = images[index]
        guard image.width > width else { return image }
        let height = Int((Double(image.height) * Double(width) / Double(image.width)).rounded())
        return try ImageScaling.resize(image, to: CGSize(width: width, height: height))
    }
}

/// 磁盘上的图片文件（从相册导出到临时目录、分享扩展交来的文件）。
public struct FileImageSource: StitchImageSource {
    public let urls: [URL]

    public init(_ urls: [URL]) { self.urls = urls }

    public var count: Int { urls.count }

    public func pixelSize(at index: Int) throws -> CGSize {
        guard let source = CGImageSourceCreateWithURL(urls[index] as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int
        else { throw ImageIOError.cannotOpen(urls[index]) }
        return CGSize(width: width, height: height)
    }

    public func image(at index: Int) throws -> CGImage { try ImageFile.load(urls[index]) }

    public func analysisImage(at index: Int, width: Int) throws -> CGImage {
        let size = try pixelSize(at: index)
        let maxSide = Int(max(size.width, size.height) * Double(width) / size.width)
        return try ImageFile.loadThumbnail(urls[index], maxPixelSize: maxSide)
    }
}

public enum ImageScaling {
    public static func resize(_ image: CGImage, to size: CGSize) throws -> CGImage {
        let width = Int(size.width), height = Int(size.height)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw StitchError.renderFailed }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw StitchError.renderFailed }
        return result
    }
}
