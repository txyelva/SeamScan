import CoreGraphics

/// 给扫描页应用滤镜。
public protocol ImageEnhancing: Sendable {
    func apply(_ filter: ScanFilter, to image: CGImage) throws -> CGImage
}

/// 默认实现：「扫描件 / 灰度 / 黑白」三种都走 `ScanLook`，先去阴影、去色偏，再按模式输出（M6-1）。
/// 名字沿用 M2-2 时的 `CoreImageEnhancer`，App 和测试不用改调用处。
public struct CoreImageEnhancer: ImageEnhancing {
    private let look: ScanLook

    public init(look: ScanLook = ScanLook()) {
        self.look = look
    }

    public func apply(_ filter: ScanFilter, to image: CGImage) throws -> CGImage {
        switch filter {
        case .original: image
        case .enhanced: try look.apply(image, mode: .color)
        case .grayscale: try look.apply(image, mode: .grayscale)
        case .blackWhite: try look.apply(image, mode: .blackWhite)
        }
    }
}
