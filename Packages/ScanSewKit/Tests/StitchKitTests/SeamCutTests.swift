import CoreGraphics
import Testing
@testable import StitchKit

@Suite("拼缝双侧切换行：上一张保留到哪行、下一张从哪行开始（M1-overlay-bar，供 S1 双侧拖动）")
struct SeamCutTests {
    let analysis = StitchAnalysis(
        imageSizes: Array(repeating: CGSize(width: 100, height: 600), count: 3),
        fixedRegions: FixedRegions(top: 60, bottom: 50),
        overlaps: [OverlapResult(offset: 300, confidence: 0.9), OverlapResult(offset: 250, confidence: 0.3)]
    )

    @Test("不给 cuts 时与原来的 makePlan 逐字段相同；读回的两个数满足 下一张起点 = 上一张切换行 − offset")
    func noCutsUnchanged() throws {
        let overrides = [1: SeamOverride(offset: 240, cutPosition: 0.2)]
        let original = try StitchPlanner.makePlan(analysis, overrides: overrides)
        #expect(try StitchPlanner.makePlan(analysis, overrides: overrides, cuts: [:]) == original)
        #expect(try StitchPipeline().plan(analysis, overrides: overrides, cuts: [:]) == original)
        for (i, offset) in [300, 240].enumerated() {
            let cut = try #require(original.cut(at: i))
            #expect(cut.lowerStart == cut.upperEnd - offset)
        }
    }

    @Test("分别指定两侧：长图按两个数取行，对齐和标橙照旧；同时有 cutPosition 时以 cuts 为准")
    func independentRows() throws {
        let cuts = [0: SeamCut(upperEnd: 500, lowerStart: 230), 1: SeamCut(upperEnd: 420, lowerStart: 60)]
        let plan = try StitchPlanner.makePlan(analysis, overrides: [0: SeamOverride(cutPosition: 0.9)], cuts: cuts)
        #expect(plan.cut(at: 0) == cuts[0])
        #expect(plan.cut(at: 1) == cuts[1])
        #expect(plan.segments.map(\.sourceRect) == [
            CGRect(x: 0, y: 0, width: 100, height: 60),     // 第 1 张顶栏
            CGRect(x: 0, y: 60, width: 100, height: 440),   // 第 1 张 60..<500
            CGRect(x: 0, y: 230, width: 100, height: 190),  // 第 2 张 230..<420
            CGRect(x: 0, y: 60, width: 100, height: 490),   // 第 3 张 60..<550
            CGRect(x: 0, y: 550, width: 100, height: 50),   // 第 3 张底栏
        ])
        #expect(plan.canvasSize.height == 1230, "\(plan.canvasSize)")
        #expect(plan.seams.map(\.overlap) == analysis.overlaps)
        #expect(plan.seams.map(\.isLowConfidence) == [false, true])
        #expect(plan.seams.map(\.canvasY) == [500, 690])
    }

    @Test("手动切换行可以越过固定区域（把识别出的悬浮栏拉回来）；超出原图的部分夹到边界，同一张图的范围不倒置")
    func clamped() throws {
        // 上一张拉到底：包含它的固定底栏（550..<600）；下一张从 −20 → 0：包含它的顶栏
        let showBars = try StitchPlanner.makePlan(analysis, cuts: [0: SeamCut(upperEnd: 900, lowerStart: -20)])
        #expect(showBars.cut(at: 0) == SeamCut(upperEnd: 600, lowerStart: 0))
        #expect(showBars.segments[1].sourceRect == CGRect(x: 0, y: 60, width: 100, height: 540))
        // 拉回去：与自动结果相同
        let back = try StitchPlanner.makePlan(analysis, cuts: [0: try #require(try StitchPlanner.makePlan(analysis).cut(at: 0))])
        #expect(back == (try StitchPlanner.makePlan(analysis)))

        // 第 2 张从 0 开始，保留到 −10 → 夹成 0（一行都不取，不倒置）；第 3 张从 700 → 550（只剩底栏）
        let plan = try StitchPlanner.makePlan(analysis, cuts: [0: SeamCut(upperEnd: 500, lowerStart: 0),
                                                               1: SeamCut(upperEnd: -10, lowerStart: 700)])
        #expect(!plan.segments.contains { $0.sourceIndex == 1 })
        #expect(plan.cut(at: 0) == nil, "第 2 张没有任何行进入长图")
        #expect(plan.segments.allSatisfy { $0.sourceRect.height > 0 && $0.sourceRect.minY >= 0 && $0.sourceRect.maxY <= 600 })
        #expect(plan.segments.last == StitchSegment(sourceIndex: 2, sourceRect: CGRect(x: 0, y: 550, width: 100, height: 50),
                                                    destinationY: 60 + 440))
    }
}
