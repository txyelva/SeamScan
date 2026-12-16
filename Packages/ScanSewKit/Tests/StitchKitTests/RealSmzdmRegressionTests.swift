import CoreGraphics
import Foundation
import SharedKit
import Testing
@testable import StitchKit

extension UserFixtures {
    /// iPhone 什么值得买首页连续三屏（1284×2778 PNG），2026-12-09。顶栏搜索热词每张都变（「手机」→「nas」），
    /// 第一张是展开的大顶栏；底部是 iOS 26 液态玻璃悬浮标签栏（透出内容、左侧图标从「兴趣」变为「回顶部」）。
    /// 两两滑动 1474 / 2001 行（53% / 72% 屏高），第二对的干净重叠只有 91 行
    static let smzdm = directory("smzdm-liquid-glass-20261209", probe: "IMG_8627.PNG")
    static var smzdmURLs: [URL] { ["IMG_8627.PNG", "IMG_8628.PNG", "IMG_8629.PNG"].map { smzdm!.appending(path: $0) } }
}

@Suite("真实什么值得买：动态顶栏 + 液态玻璃底栏 + 大幅滑动（本机样本）",
       .enabled(if: UserFixtures.smzdm != nil, "没有本机样本 build/user-fixtures/smzdm-liquid-glass-20261209"))
struct RealSmzdmRegressionTests {
    /// 独立核对（Python 全图逐行搜索：内容列逐像素平均差 ≤ 1 的最长连续有内容行）：1474 / 2001
    static let truth = [1474, 2001]

    @Test("两条拼缝都可信（0 处需确认），测出动态顶栏和玻璃底栏，长图逐像素无缝、中间不夹栏")
    func smzdmThreeShots() async throws {
        let source = FileImageSource(UserFixtures.smzdmURLs)
        let analysis = try await StitchPipeline().analyze(source)
        print("[smzdm] fixed=\(analysis.fixedRegions) overlaps=\(analysis.overlaps)")
        #expect(analysis.overlaps.map(\.offset) == Self.truth)
        for seam in analysis.overlaps { #expect(seam.confidence >= StitchOptions().lowConfidenceThreshold, "橙缝：\(seam)") }
        // 顶栏：状态栏 + 搜索栏 + 推荐/关注（第 2、3 张约 0…440 行）；底栏：玻璃标签栏及其阴影（约 2527 行起）
        #expect((420...560).contains(analysis.fixedRegions.top), "顶栏 \(analysis.fixedRegions.top)")
        #expect((230...270).contains(analysis.fixedRegions.bottom), "底栏 \(analysis.fixedRegions.bottom)")

        let plan = try StitchPipeline().plan(analysis)
        #expect(!plan.seams.contains { $0.isLowConfidence })
        let height = 2778
        #expect(Int(plan.canvasSize.height) == height + Self.truth.reduce(0, +), "长图高度 \(plan.canvasSize)")
        for segment in plan.segments {
            if segment.sourceIndex < 2 {
                #expect(Int(segment.sourceRect.maxY) <= height - analysis.fixedRegions.bottom, "第 \(segment.sourceIndex + 1) 张的玻璃底栏进入长图：\(segment.sourceRect)")
            }
            if segment.sourceIndex > 0 {
                #expect(Int(segment.sourceRect.minY) >= analysis.fixedRegions.top, "第 \(segment.sourceIndex + 1) 张的顶栏进入长图：\(segment.sourceRect)")
            }
        }

        // 无缝：每条拼缝处，下一张接上的若干行与上一张在同一位移下的内容逐像素一致
        let planes = try (0..<3).map { try LumaPlane(source.image(at: $0)) }
        let columns = 0..<(planes[0].width - Int(Double(planes[0].width) * CandidateVerifier.scrollIndicatorFraction))
        for i in 0..<2 {
            let a = try #require(plan.segments.last { $0.sourceIndex == i })
            let b = try #require(plan.segments.first { $0.sourceIndex == i + 1 })
            #expect(Int(b.sourceRect.minY) + Self.truth[i] == Int(a.sourceRect.maxY), "拼缝 \(i)：\(a.sourceRect) / \(b.sourceRect)")
            for k in -12..<12 {
                let lowerY = Int(b.sourceRect.minY) + k
                let difference = planes[i].rowDifference(lowerY + Self.truth[i], planes[i + 1], lowerY, columns: columns)
                #expect(difference <= 1, "拼缝 \(i) 附近第 \(k) 行差 \(difference)")
            }
        }

        // 验收图：设置 SCANSEW_STITCH_EXPORT=<目录> 时导出修复前（逐张整屏，Build 16 的结果）和修复后的长图
        if let directory = ProcessInfo.processInfo.environment["SCANSEW_STITCH_EXPORT"] {
            let url = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let before = StitchAnalysis(imageSizes: analysis.imageSizes, fixedRegions: .none,
                                        overlaps: [OverlapResult(offset: height, confidence: 0), OverlapResult(offset: height, confidence: 0)])
            try CoreGraphicsStitchRenderer().render(try StitchPipeline().plan(before), source: source,
                                                    to: url.appending(path: "before.png"), format: .png)
            try CoreGraphicsStitchRenderer().render(plan, source: source, to: url.appending(path: "after.png"), format: .png)
            let seams = plan.seams.map { "\($0.canvasY)" }.joined(separator: ",")
            try "\(seams)\n\(analysis.fixedRegions.top),\(analysis.fixedRegions.bottom)\n".write(
                to: url.appending(path: "seams.txt"), atomically: true, encoding: .utf8)
        }
    }

    @Test("干净带搜寻：两对图各自唯一，位移与独立核对一致，从干净带量出的栏不越过对方的重叠")
    func cleanBandPerPair() throws {
        let source = FileImageSource(UserFixtures.smzdmURLs)
        for i in 0..<2 {
            let upper = try LumaPlane(source.image(at: i)), lower = try LumaPlane(source.image(at: i + 1))
            let match = try #require(CleanBandSearch.search(upper: upper, lower: lower, fixed: .none, minimumOverlap: 40))
            #expect(match.shift == Self.truth[i])
            #expect(match.rivalRows * 2 <= match.informativeRows, "\(match)")
            let bars = try #require(CleanBandSearch.measure(upper: upper, lower: lower, fixed: .none, match: match))
            print("[smzdm] pair \(i) \(match) bars=\(bars.top ?? -1),\(bars.bottom ?? -1)")
            #expect((bars.top ?? 0) <= match.band.lowerBound)
            #expect((bars.bottom ?? 0) <= 2778 - match.band.upperBound - match.shift)
            #expect((230...270).contains(bars.bottom ?? 0), "玻璃底栏 \(String(describing: bars.bottom))")
        }
    }
}

@Suite("干净带测栏不误伤屏幕固定渐变（固定背景应用 本机样本）",
       .enabled(if: UserFixtures.echo != nil, "没有本机样本 build/user-fixtures/gradient-home"))
struct RealEchoCleanBandTests {
    @Test("渐变下只有一段逐像素吻合：位移虽对，但量出的「栏」超过 25% 屏高，不采用，交回原来的按形状比较")
    func gradientIsNotABar() throws {
        let source = FileImageSource(UserFixtures.echoURLs)
        let upper = try LumaPlane(source.image(at: 1)), lower = try LumaPlane(source.image(at: 2))
        let match = try #require(CleanBandSearch.search(upper: upper, lower: lower, fixed: .none, minimumOverlap: 40))
        #expect(match.shift == 1762)
        #expect(CleanBandSearch.measure(upper: upper, lower: lower, fixed: .none, match: match) == nil)
    }
}
