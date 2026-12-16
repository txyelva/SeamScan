import CoreGraphics
@testable import StitchKit

/// 在 `SyntheticScreenshots` 的每一屏旁边加一条固定竖向侧栏（Duo 侧栏）。
///
/// 侧栏自上而下：竖排灵动岛 → 时间（从第 `timeChangesAt` 张起换一个数字，模拟 22:31 → 22:32）→ 信号环
/// → 一段干净的底色空隙 → 5 个图标的竖排导航胶囊。底色带一点横向渐变。
/// `evenIcons` 时侧栏从上到下均匀排满图标（间隔只有 4 行），没有可以分界的空隙（「单份侧栏」降级）。
struct SyntheticRailScreenshots {
    enum Side { case left, right }

    let base: SyntheticScreenshots
    let screenshots: [CGImage]
    let railWidth: Int
    let side: Side
    /// 干净空隙所在的行（侧栏坐标）
    let gap: Range<Int>

    var width: Int { base.screenshots[0].width + railWidth }
    var contentX: Int { side == .left ? railWidth : 0 }
    var railX: Int { side == .left ? 0 : base.screenshots[0].width }

    static func make(
        side: Side = .right, dark: Bool = true, railWidth: Int = 70, timeChangesAt: Int = 2,
        evenIcons: Bool = false, base: SyntheticScreenshots = .make()
    ) -> SyntheticRailScreenshots {
        let height = base.screenshots[0].height
        let contentWidth = base.screenshots[0].width
        let gap = 205..<330
        func rail(_ index: Int) -> CGImage {
            SyntheticScreenshots.drawImage(width: railWidth, height: height) { ctx in
                func fill(_ gray: CGFloat, _ rect: CGRect) {
                    ctx.setFillColor(gray: gray, alpha: 1)
                    ctx.fill(SyntheticScreenshots.flipped(rect, canvasHeight: height))
                }
                for x in 0..<railWidth {
                    let t = CGFloat(x) / CGFloat(railWidth)
                    fill(dark ? 0.08 + 0.03 * t : 0.95 - 0.03 * t, CGRect(x: x, y: 0, width: 1, height: height))
                }
                let ink: CGFloat = dark ? 0.92 : 0.15
                let w = railWidth
                if evenIcons {
                    for y in stride(from: 12, to: height - 20, by: 22) {
                        fill(ink, CGRect(x: w / 3, y: y, width: w / 3, height: 18))
                    }
                    return
                }
                fill(dark ? 0 : 0.3, CGRect(x: w / 5, y: 20, width: w * 3 / 5, height: 100)) // 灵动岛
                fill(ink, CGRect(x: w / 3, y: 60, width: w / 3, height: 20))
                for digit in 0..<4 { // 时间
                    let changed = digit == 3 && index >= timeChangesAt
                    fill(ink, CGRect(x: 6 + digit * (w - 12) / 4, y: 140, width: (w - 12) / 4 - 4, height: changed ? 12 : 20))
                }
                fill(ink, CGRect(x: w / 4, y: 172, width: w / 2, height: 4)) // 信号环
                fill(ink, CGRect(x: w / 4, y: 176, width: 4, height: 20))
                fill(ink, CGRect(x: w * 3 / 4 - 4, y: 176, width: 4, height: 20))
                fill(dark ? 0.2 : 0.85, CGRect(x: 4, y: 330, width: w - 8, height: 250)) // 导航胶囊
                for icon in 0..<5 {
                    fill(ink, CGRect(x: w / 2 - 11, y: 345 + icon * 46, width: 22, height: 22))
                }
            }
        }
        let shots = base.screenshots.enumerated().map { index, content in
            SyntheticScreenshots.drawImage(width: contentWidth + railWidth, height: height) { ctx in
                let railImage = rail(index)
                let flipped = { (x: Int, image: CGImage) in
                    ctx.draw(image, in: CGRect(x: x, y: 0, width: image.width, height: image.height))
                }
                flipped(side == .left ? railWidth : 0, content)
                flipped(side == .left ? 0 : contentWidth, railImage)
            }
        }
        return SyntheticRailScreenshots(base: base, screenshots: shots, railWidth: railWidth, side: side,
                                        gap: evenIcons ? 0..<0 : gap)
    }

    /// 已知正确答案的分析结果（侧栏宽度用真实值）。
    func analysis(splitY: Int) -> StitchAnalysis {
        let rail = SideRail(width: railWidth, splitY: splitY, fillRow: splitY)
        var analysis = base.analysis
        analysis.imageSizes = screenshots.map { CGSize(width: $0.width, height: $0.height) }
        analysis.sideRails = side == .left ? FixedSideRails(left: rail) : FixedSideRails(right: rail)
        return analysis
    }
}
