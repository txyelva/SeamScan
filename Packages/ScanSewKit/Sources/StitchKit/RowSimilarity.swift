import Accelerate
import Foundation

/// 「同一行内容」的另一种判断：不要求像素逐个相同，只看形状（M1-overlay-bar，固定背景样本实测）。
///
/// 有些 App 的背景是一张固定在屏幕上的渐变，卡片和空白处半透明地透出它。同一段内容滚到屏幕上不同位置时，
/// 整体亮度差 2–5 级，像素逐个比较永远对不上（实测正确位移处 0% 的行平均差 ≤ 1），候选验证只能判成不重叠。
/// 这里先水平平滑（去掉背景的抖动噪点），再算两行的零均值归一化相关：亮度整体偏移、轻微增益都不影响，
/// 内容不同（包括被悬浮栏遮住、透出模糊）时相关明显下降。
/// 实测：同一内容的信息行相关 ≥ 0.996；被悬浮栏遮住的行 0.3–0.55；空白行平滑后细节 ≤ 0.62，不参与判断。
enum RowSimilarity {
    /// 水平平滑的窗口（像素）。3 倍屏上约 3 pt，比背景抖动噪点宽，比文字笔画窄
    static let smoothing = 9
    /// 平滑后相邻像素平均差不低于这个值才算信息行（空白行约 0.1–0.6，文字、图片行 ≥ 1.4）
    static let informativeDetail = 1.0
    /// 两个信息行的相关不低于这个值，算同一行内容
    static let minimumCorrelation = 0.99
    /// 两个空白行的平均亮度差不超过这个值，算同一行（背景渐变在不同位置差 2–5 级；悬浮栏边缘差 ≥ 12）
    static let flatTolerance = 6.0

    struct Row {
        var informative: Bool
        var mean: Double
        /// 零均值、单位长度的平滑行（只对信息行有意义）
        var normalized: [Float]
    }

    /// - Parameter step: 平滑后每隔这么多列取一个值组成比较向量（平滑后相邻列几乎相同，抽样只为省时间）
    static func row(_ plane: LumaPlane, _ y: Int, columns: Range<Int>, step: Int = 1) -> Row {
        let start = max(0, columns.lowerBound), end = min(plane.width, columns.upperBound)
        let count = end - start
        guard count > smoothing * 2 else { return Row(informative: false, mean: 0, normalized: []) }
        var raw = [Float](repeating: 0, count: count)
        plane.pixels.withUnsafeBufferPointer { buffer in
            raw.withUnsafeMutableBufferPointer { vDSP_vfltu8(buffer.baseAddress! + y * plane.width + start, 1, $0.baseAddress!, 1, vDSP_Length(count)) }
        }
        // 盒式平滑（边缘按最近值延伸）
        let half = smoothing / 2
        var prefix = [Float](repeating: 0, count: count + 1)
        for i in 0..<count { prefix[i + 1] = prefix[i] + raw[i] }
        var smooth = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let a = max(0, i - half), b = min(count, i + half + 1)
            smooth[i] = (prefix[b] - prefix[a]) / Float(b - a)
        }
        var mean: Float = 0
        vDSP_meanv(smooth, 1, &mean, vDSP_Length(count))
        var detail: Float = 0
        smooth.withUnsafeBufferPointer { s in
            var diff = [Float](repeating: 0, count: count - 1)
            vDSP_vsub(s.baseAddress!, 1, s.baseAddress! + 1, 1, &diff, 1, vDSP_Length(count - 1))
            vDSP_meamgv(diff, 1, &detail, vDSP_Length(count - 1))
        }
        guard Double(detail) >= informativeDetail else { return Row(informative: false, mean: Double(mean), normalized: []) }
        if step > 1 { smooth = stride(from: 0, to: count, by: step).map { smooth[$0] } }
        let length = smooth.count
        var negativeMean = -mean
        vDSP_meanv(smooth, 1, &negativeMean, vDSP_Length(length))
        negativeMean = -negativeMean
        vDSP_vsadd(smooth, 1, &negativeMean, &smooth, 1, vDSP_Length(length))
        var norm: Float = 0
        vDSP_svesq(smooth, 1, &norm, vDSP_Length(length))
        var scale = 1 / max(norm.squareRoot(), 1e-6)
        vDSP_vsmul(smooth, 1, &scale, &smooth, 1, vDSP_Length(length))
        return Row(informative: true, mean: Double(mean), normalized: smooth)
    }

    /// 比较结果：两行都是信息行时给出是否同一内容；一个信息行、一个空白行算不同；两个空白行按平均亮度比较。
    enum Verdict { case same, different, blank }

    static func compare(_ a: Row, _ b: Row) -> Verdict {
        switch (a.informative, b.informative) {
        case (true, true):
            var dot: Float = 0
            vDSP_dotpr(a.normalized, 1, b.normalized, 1, &dot, vDSP_Length(min(a.normalized.count, b.normalized.count)))
            return Double(dot) >= minimumCorrelation ? .same : .different
        case (false, false):
            return abs(a.mean - b.mean) <= flatTolerance ? .blank : .different
        default:
            return .different
        }
    }

    static func compare(_ upper: LumaPlane, _ upperY: Int, _ lower: LumaPlane, _ lowerY: Int, columns: Range<Int>) -> Verdict {
        compare(row(upper, upperY, columns: columns), row(lower, lowerY, columns: columns))
    }
}
