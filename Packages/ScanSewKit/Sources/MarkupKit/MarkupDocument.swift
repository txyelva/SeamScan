import CoreGraphics
import Foundation
import StitchKit

/// sRGB 的八位 RGBA 通道，透明度 0 为全透明，255 为不透明。
public struct MarkupColor: Codable, Equatable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
    public let alpha: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

/// 原图左上角为原点，y 向下。位置、宽度、字号和笔刷半径都以原图像素计。
public enum MarkupItem: Codable, Equatable, Sendable {
    case rect(bounds: CGRect, color: MarkupColor, lineWidth: CGFloat)
    case arrow(start: CGPoint, end: CGPoint, color: MarkupColor, lineWidth: CGFloat)
    case text(origin: CGPoint, text: String, color: MarkupColor, fontSize: CGFloat)
    case counter(center: CGPoint, number: Int, color: MarkupColor, radius: CGFloat)
    case mosaic(points: [CGPoint], radius: CGFloat)
    case highlight(bounds: CGRect, color: MarkupColor)

    /// 马赛克沿笔划复用拼接渲染器的数据约定。
    public var stitchRedaction: StitchRedaction? {
        guard case let .mosaic(points, radius) = self else { return nil }
        return StitchRedaction(kind: .mosaic, points: points, radius: radius)
    }
}

public struct MarkupDocument: Sendable {
    public let baseImage: CGImage
    /// 按绘制顺序排列，后面的标注覆盖前面的内容。
    public var items: [MarkupItem]

    public init(baseImage: CGImage, items: [MarkupItem] = []) {
        self.baseImage = baseImage
        self.items = items
    }
}

public protocol MarkupRendering: Sendable {
    /// 合成原尺寸图像。渲染失败时抛出错误。
    func render(_ document: MarkupDocument) throws -> CGImage
}
