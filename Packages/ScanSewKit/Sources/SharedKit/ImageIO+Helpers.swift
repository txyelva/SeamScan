import CoreGraphics
import Foundation
import ImageIO

public enum ImageIOError: Error, Equatable {
    case cannotOpen(URL)
    case cannotDecode(URL)
    case cannotCreateDestination(URL)
    case cannotFinalize(URL)
}

/// 读写图片的基础工具。只依赖 ImageIO，扩展里也能用。
public enum ImageFile {
    /// 读入整张图（不缩放）。
    public static func load(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ImageIOError.cannotOpen(url) }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else {
            throw ImageIOError.cannotDecode(url)
        }
        return image
    }

    /// 读入缩略图，最长边不超过 `maxPixelSize`。适合列表预览，也适合做重叠检测的低分辨率输入。
    public static func loadThumbnail(_ url: URL, maxPixelSize: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ImageIOError.cannotOpen(url) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ImageIOError.cannotDecode(url)
        }
        return image
    }

    /// 写出图片。`quality` 只对 JPEG/HEIC 有效（0...1）。
    public static func write(_ image: CGImage, to url: URL, format: ImageFormat, quality: Double = 0.9) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.utType.identifier as CFString, 1, nil) else {
            throw ImageIOError.cannotCreateDestination(url)
        }
        var properties: [CFString: Any] = [:]
        if format != .png { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ImageIOError.cannotFinalize(url) }
    }
}
