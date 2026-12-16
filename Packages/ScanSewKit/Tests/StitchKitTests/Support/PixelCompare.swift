import CoreGraphics

/// 把图片画进统一格式的 RGBA 缓冲区后逐字节比较。
enum PixelCompare {
    static func rgba(_ image: CGImage) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: image.width * image.height * 4)
        buffer.withUnsafeMutableBytes { raw in
            let ctx = CGContext(
                data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return buffer
    }

    /// 尺寸相同且像素完全一致时返回 nil；否则返回第一处不同的行号（y 轴向下）或尺寸说明。
    static func firstDifference(_ a: CGImage, _ b: CGImage) -> String? {
        guard a.width == b.width, a.height == b.height else {
            return "尺寸不同：\(a.width)x\(a.height) vs \(b.width)x\(b.height)"
        }
        let pa = rgba(a), pb = rgba(b)
        let rowBytes = a.width * 4
        for row in 0..<a.height where pa[row * rowBytes ..< (row + 1) * rowBytes] != pb[row * rowBytes ..< (row + 1) * rowBytes] {
            return "第 \(row) 行像素不同"
        }
        return nil
    }
}
