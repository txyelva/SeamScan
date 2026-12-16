import CoreGraphics
import Foundation

/// 8 位 RGBX 像素（每像素 4 字节、行无填充，sRGB）。整页修整（`PagePolish`）在它上面读写。
struct PageRaster: @unchecked Sendable {
    var width: Int
    var height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init?(_ image: CGImage) {
        self.init(image, width: image.width, height: image.height)
    }

    /// 缩小到长边正好 `maxLongSide`（本来就不大时原样）。不论原图多大，分析图尺寸都一样：
    /// 审片预览（长边 1200）和保存时的全分辨率原图得到同样的判断。
    init?(_ image: CGImage, maxLongSide: Int) {
        let long = max(image.width, image.height)
        guard long > maxLongSide else { self.init(image); return }
        let scale = Double(maxLongSide) / Double(long)
        self.init(image, width: max(1, Int((Double(image.width) * scale).rounded())),
                  height: max(1, Int((Double(image.height) * scale).rounded())))
    }

    private init?(_ image: CGImage, width w: Int, height h: Int) {
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        self.init(width: w, height: h, pixels: pixels)
    }

    var hasBroadColorArtwork: Bool {
        let step = max(1, min(width, height) / 64)
        var colored = 0, denseColor = 0, total = 0
        for y in stride(from: height / 8, to: height - height / 8, by: step) {
            for x in stride(from: width / 8, to: width - width / 8, by: step) {
                let i = (y * width + x) * 4
                let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                let brightest = max(r, g, b)
                if brightest - min(r, g, b) > 42 {
                    colored += 1
                    if brightest < 195 { denseColor += 1 }
                }
                total += 1
            }
        }
        // Uniform yellow paper can be highly saturated. A cover also has
        // substantial colored ink in the midtones and shadows.
        return total > 0 && colored * 100 >= total * 55 && denseColor * 100 >= total * 16
    }

    func makeImage() -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// 双线性取样（连续坐标，像素中心在 +0.5），超出画面时取最近的边缘像素
    @inline(__always)
    static func sample(_ base: UnsafePointer<UInt8>, width: Int, height: Int, x: Double, y: Double)
        -> (Float, Float, Float)
    {
        let fx = x - 0.5, fy = y - 0.5
        let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down))
        let tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
        let xa = min(width - 1, max(0, x0)), xb = min(width - 1, max(0, x0 + 1))
        let ya = min(height - 1, max(0, y0)), yb = min(height - 1, max(0, y0 + 1))
        let p00 = base + (ya * width + xa) * 4, p10 = base + (ya * width + xb) * 4
        let p01 = base + (yb * width + xa) * 4, p11 = base + (yb * width + xb) * 4
        let w00 = (1 - tx) * (1 - ty), w10 = tx * (1 - ty), w01 = (1 - tx) * ty, w11 = tx * ty
        return (
            Float(p00[0]) * w00 + Float(p10[0]) * w10 + Float(p01[0]) * w01 + Float(p11[0]) * w11,
            Float(p00[1]) * w00 + Float(p10[1]) * w10 + Float(p01[1]) * w01 + Float(p11[1]) * w11,
            Float(p00[2]) * w00 + Float(p10[2]) * w10 + Float(p01[2]) * w01 + Float(p11[2]) * w11
        )
    }

    /// 按单应变换重采样：输出 (x, y) 像素中心 + `offset` → `inverse` → 原图连续坐标。
    /// `valid[i] = 1` 表示取样点落在原图里（落到外面的像素先按最近边缘填，之后由修整当背景补纸色）。
    func warped(inverse: PageTransform, width ow: Int, height oh: Int, offset: (x: Double, y: Double) = (0, 0))
        -> (raster: PageRaster, valid: [UInt8])
    {
        var out = [UInt8](repeating: 255, count: ow * oh * 4)
        var valid = [UInt8](repeating: 0, count: ow * oh)
        let w = width, h = height
        let slack = 0.75
        pixels.withUnsafeBufferPointer { source in
            out.withUnsafeMutableBufferPointer { target in
                valid.withUnsafeMutableBufferPointer { flags in
                    let src = UnsafeSendable(source.baseAddress!)
                    let dst = UnsafeSendable(target.baseAddress!)
                    let ok = UnsafeSendable(flags.baseAddress!)
                    let chunks = max(1, min(oh, ProcessInfo.processInfo.activeProcessorCount * 4))
                    DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                        let y0 = oh * chunk / chunks, y1 = oh * (chunk + 1) / chunks
                        for y in y0..<y1 {
                            for x in 0..<ow {
                                let (sx, sy) = inverse.apply(Double(x) + 0.5 + offset.x, Double(y) + 0.5 + offset.y)
                                let (r, g, b) = Self.sample(src.pointer, width: w, height: h, x: sx, y: sy)
                                let o = (y * ow + x) * 4
                                dst.pointer[o] = UInt8(min(255, max(0, r + 0.5)))
                                dst.pointer[o + 1] = UInt8(min(255, max(0, g + 0.5)))
                                dst.pointer[o + 2] = UInt8(min(255, max(0, b + 0.5)))
                                dst.pointer[o + 3] = 255
                                let inside = sx >= -slack && sy >= -slack && sx <= Double(w) + slack && sy <= Double(h) + slack
                                ok.pointer[y * ow + x] = inside ? 1 : 0
                            }
                        }
                    }
                }
            }
        }
        return (PageRaster(width: ow, height: oh, pixels: out), valid)
    }
}

/// 只在已知不会并发写同一位置时，把指针交给 `concurrentPerform` 的各个分块
struct UnsafeSendable<P>: @unchecked Sendable {
    let pointer: P
    init(_ pointer: P) { self.pointer = pointer }
}

/// 平面单应变换（3×3，行优先），把 (x, y, 1) 映到 (x', y', w')。
struct PageTransform: Sendable, Equatable, Codable {
    var m: [Double]

    static let identity = PageTransform(m: [1, 0, 0, 0, 1, 0, 0, 0, 1])

    static func translation(_ tx: Double, _ ty: Double) -> PageTransform { PageTransform(m: [1, 0, tx, 0, 1, ty, 0, 0, 1]) }
    static func scale(_ sx: Double, _ sy: Double) -> PageTransform { PageTransform(m: [sx, 0, 0, 0, sy, 0, 0, 0, 1]) }

    @inline(__always)
    func apply(_ x: Double, _ y: Double) -> (Double, Double) {
        let w = m[6] * x + m[7] * y + m[8]
        let iw = abs(w) < 1e-12 ? 1e12 : 1 / w
        return ((m[0] * x + m[1] * y + m[2]) * iw, (m[3] * x + m[4] * y + m[5]) * iw)
    }

    /// a ∘ b：先 b 后 a
    static func * (a: PageTransform, b: PageTransform) -> PageTransform {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { for k in 0..<3 { r[i * 3 + j] += a.m[i * 3 + k] * b.m[k * 3 + j] } } }
        return PageTransform(m: r).normalized
    }

    var normalized: PageTransform {
        guard abs(m[8]) > 1e-12 else { return self }
        return PageTransform(m: m.map { $0 / m[8] })
    }

    var inverse: PageTransform? {
        let a = m
        let c00 = a[4] * a[8] - a[5] * a[7], c01 = a[5] * a[6] - a[3] * a[8], c02 = a[3] * a[7] - a[4] * a[6]
        let det = a[0] * c00 + a[1] * c01 + a[2] * c02
        guard abs(det) > 1e-14 else { return nil }
        let inv = [
            c00, a[2] * a[7] - a[1] * a[8], a[1] * a[5] - a[2] * a[4],
            c01, a[0] * a[8] - a[2] * a[6], a[2] * a[3] - a[0] * a[5],
            c02, a[1] * a[6] - a[0] * a[7], a[0] * a[4] - a[1] * a[3],
        ].map { $0 / det }
        return PageTransform(m: inv).normalized
    }

    /// 四点对应求单应（h33 = 1）
    static func mapping(from src: [(Double, Double)], to dst: [(Double, Double)]) -> PageTransform? {
        guard src.count == 4, dst.count == 4 else { return nil }
        var a = [Double](repeating: 0, count: 64), b = [Double](repeating: 0, count: 8)
        for i in 0..<4 {
            let (x, y) = src[i], (u, v) = dst[i]
            let r0 = (2 * i) * 8, r1 = (2 * i + 1) * 8
            a[r0 + 0] = x; a[r0 + 1] = y; a[r0 + 2] = 1; a[r0 + 6] = -u * x; a[r0 + 7] = -u * y; b[2 * i] = u
            a[r1 + 3] = x; a[r1 + 4] = y; a[r1 + 5] = 1; a[r1 + 6] = -v * x; a[r1 + 7] = -v * y; b[2 * i + 1] = v
        }
        guard let s = Dewarp.solve(a, b, size: 8), s.allSatisfy(\.isFinite) else { return nil }
        return PageTransform(m: s + [1])
    }

    func isNearIdentity(within tolerance: Double = 1e-9) -> Bool {
        zip(m, PageTransform.identity.m).allSatisfy { abs($0 - $1) <= tolerance }
    }
}
