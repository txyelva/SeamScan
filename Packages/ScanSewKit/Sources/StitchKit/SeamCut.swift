import Foundation

/// 一条拼缝两侧各自的切换行（编辑页双侧拖动用）。坐标是各自原图的像素行，y 轴向下。
///
/// `SeamOverride` 的 `offset` + `cutPosition` 只有一个自由度：下一张起点恒等于「上一张切换行 − offset」。
/// 双侧拖动要分别指定两边（例如跳过几行重复内容，或让下一张从栏下面开始），所以单独用这个类型，
/// 不改变对齐（`SeamMarker.overlap` 照旧显示检测或手动修正的偏移）。
public struct SeamCut: Equatable, Codable, Sendable {
    /// 上一张保留到第几行（不含）
    public var upperEnd: Int
    /// 下一张从第几行开始
    public var lowerStart: Int

    public init(upperEnd: Int, lowerStart: Int) {
        self.upperEnd = upperEnd
        self.lowerStart = lowerStart
    }
}

extension StitchPlan {
    /// 读回第 `seam` 条拼缝（第 seam 与 seam+1 张之间）实际的切换行：
    /// 上一张最后一段的下沿、下一张第一段的上沿。某一侧在长图里没有任何行时返回 nil。
    public func cut(at seam: Int) -> SeamCut? {
        guard let upper = segments.last(where: { $0.sourceIndex == seam }),
              let lower = segments.first(where: { $0.sourceIndex == seam + 1 }) else { return nil }
        return SeamCut(upperEnd: Int(upper.sourceRect.maxY), lowerStart: Int(lower.sourceRect.minY))
    }
}
