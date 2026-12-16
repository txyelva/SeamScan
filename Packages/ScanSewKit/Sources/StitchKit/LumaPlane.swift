import Accelerate
import CoreGraphics

/// 8 位灰度图（亮度平面），所有检测算法的统一输入。
/// 内存是 RGBA 的 1/4：一张 1179×2556 的截图约 3 MB。
/// 行优先存储，第 0 行是图片最上面一行（与 StitchKit 坐标约定一致）。
public struct LumaPlane: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public private(set) var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height, "像素数量与尺寸不符")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// 从任意 CGImage 转换（经过 CoreGraphics 色彩转换，确定性的：相同输入行得到相同输出行）。
    public init(_ image: CGImage) throws {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { throw StitchError.renderFailed }
        self.init(width: width, height: height, pixels: pixels)
    }

    /// 等比缩小到指定宽度（vImage 高质量重采样）。宽度不小于原图时原样返回。
    public func scaled(toWidth targetWidth: Int) throws -> LumaPlane {
        guard targetWidth < width, targetWidth > 0 else { return self }
        let targetHeight = max(1, Int((Double(height) * Double(targetWidth) / Double(width)).rounded()))
        var output = [UInt8](repeating: 0, count: targetWidth * targetHeight)
        var source = pixels
        let error = source.withUnsafeMutableBytes { src in
            output.withUnsafeMutableBytes { dst in
                var srcBuffer = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var dstBuffer = vImage_Buffer(data: dst.baseAddress, height: vImagePixelCount(targetHeight), width: vImagePixelCount(targetWidth), rowBytes: targetWidth)
                return vImageScale_Planar8(&srcBuffer, &dstBuffer, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        guard error == kvImageNoError else { throw StitchError.renderFailed }
        return LumaPlane(width: targetWidth, height: targetHeight, pixels: output)
    }

    // MARK: 行度量

    /// 两行的平均绝对差（0...255）。用 Accelerate 向量化，调试构建下也够快。
    /// `limit` 参数保留以兼容调用方，目前不提前返回。
    public func rowDifference(_ y: Int, _ other: LumaPlane, _ otherY: Int, limit: Double? = nil) -> Double {
        precondition(width == other.width)
        let n = vDSP_Length(width)
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: width * 2) { temp in
            let fa = temp.baseAddress!, fb = temp.baseAddress! + width
            pixels.withUnsafeBufferPointer { vDSP_vfltu8($0.baseAddress! + y * width, 1, fa, 1, n) }
            other.pixels.withUnsafeBufferPointer { vDSP_vfltu8($0.baseAddress! + otherY * width, 1, fb, 1, n) }
            vDSP_vsub(fb, 1, fa, 1, fa, 1, n)
            var sum: Float = 0
            vDSP_svemg(fa, 1, &sum, n)
            return Double(sum) / Double(width)
        }
    }

    /// 只比较 `columns` 范围内像素的平均绝对差（拼缝验证用：避开右侧随滚动移动的滚动条）。
    func rowDifference(_ y: Int, _ other: LumaPlane, _ otherY: Int, columns: Range<Int>) -> Double {
        precondition(width == other.width)
        let start = max(0, columns.lowerBound), end = min(width, columns.upperBound)
        guard end > start else { return 0 }
        let count = end - start
        let n = vDSP_Length(count)
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: count * 2) { temp in
            let fa = temp.baseAddress!, fb = temp.baseAddress! + count
            pixels.withUnsafeBufferPointer { vDSP_vfltu8($0.baseAddress! + y * width + start, 1, fa, 1, n) }
            other.pixels.withUnsafeBufferPointer { vDSP_vfltu8($0.baseAddress! + otherY * width + start, 1, fb, 1, n) }
            vDSP_vsub(fb, 1, fa, 1, fa, 1, n)
            var sum: Float = 0
            vDSP_svemg(fa, 1, &sum, n)
            return Double(sum) / Double(count)
        }
    }

    /// 行内细节：相邻像素的平均绝对差。空白行、纯色色块约为 0，文字行通常 > 3。
    public func rowDetail(_ y: Int) -> Double {
        guard width > 1 else { return 0 }
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: width) { temp in
            let f = temp.baseAddress!
            pixels.withUnsafeBufferPointer { vDSP_vfltu8($0.baseAddress! + y * width, 1, f, 1, vDSP_Length(width)) }
            return Self.detail(ofFloatRow: f, width: width)
        }
    }

    /// 已转成 Float 的一行的细节值（供批量计算复用）。
    static func detail(ofFloatRow row: UnsafeMutablePointer<Float>, width: Int) -> Double {
        guard width > 1 else { return 0 }
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: width - 1) { diff in
            vDSP_vsub(row, 1, row + 1, 1, diff.baseAddress!, 1, vDSP_Length(width - 1))
            var sum: Float = 0
            vDSP_svemg(diff.baseAddress!, 1, &sum, vDSP_Length(width - 1))
            return Double(sum) / Double(width - 1)
        }
    }
}
