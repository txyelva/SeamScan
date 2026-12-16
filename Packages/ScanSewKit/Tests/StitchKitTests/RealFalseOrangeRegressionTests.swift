import Foundation
import Testing
@testable import StitchKit

/// M1-V 第二轮真实截图（样本见 docs/repros/m1-v-false-orange/README.md）。
/// 修复前：设置首页 5 条拼缝全对但 3 条误报标橙；重复列表 5 条全部按「不重叠」保留整屏。
@Suite("真实拼缝：误报与周期列表")
struct RealFalseOrangeRegressionTests {
    static let tolerance = 3
    static let threshold = StitchOptions().lowConfidenceThreshold

    func analyze(_ names: [String]) async throws -> StitchAnalysis {
        var directory = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { directory.deleteLastPathComponent() }
        directory.append(path: "docs/repros/m1-v-false-orange")
        return try await StitchPipeline().analyze(FileImageSource(names.map { directory.appending(path: $0) }))
    }

    @Test("设置首页：半透明导航栏、悬浮搜索栏、滚动条不再让正确拼缝标橙")
    func settingsHomeNoFalseOrange() async throws {
        let analysis = try await analyze((1...4).map { "settings-home-0\($0).png" })
        let truth = [245, 636, 245]
        #expect(analysis.overlaps.count == truth.count)
        for (i, seam) in analysis.overlaps.enumerated() {
            #expect(abs(seam.offset - truth[i]) <= Self.tolerance, "第 \(i + 1) 条：\(seam.offset) ≠ \(truth[i])")
            #expect(seam.confidence >= Self.threshold, "第 \(i + 1) 条误报标橙：\(seam.confidence)")
        }
    }

    @Test("重复列表（个别行文字不同）：拼在真实位置，仍然标橙交给用户确认")
    func repeatedListResolvedButOrange() async throws {
        let analysis = try await analyze(["repeated-list-00.png", "repeated-list-01.png"])
        let seam = try #require(analysis.overlaps.first)
        #expect(abs(seam.offset - 1228) <= Self.tolerance, "offset \(seam.offset) ≠ 1228")
        #expect(seam.confidence < Self.threshold)
    }

    @Test("滚到底回弹：两张可滚动区域完全相同，偏移 0 且不标橙")
    func bottomBounceIdentical() async throws {
        let analysis = try await analyze(["bottom-bounce-00.png", "bottom-bounce-01.png"])
        let seam = try #require(analysis.overlaps.first)
        #expect(seam.offset == 0)
        #expect(seam.confidence >= Self.threshold)
    }
}

/// 周期规则的纯逻辑：只有「全部行吻合」的候选才可能是答案。
@Suite("周期候选判定")
struct PeriodicDecisionTests {
    typealias V = CandidateVerifier.Verified

    @Test("真实位置缺席时（短重叠），95% 吻合的错位候选不会被选中")
    func nearMissAliasRejected() {
        let candidates = [V(offset: 534, exactFraction: 0.95, meanCost: 0.4, sampledRows: 74),
                          V(offset: 1344, exactFraction: 0.82, meanCost: 1.3, sampledRows: 77)]
        let result = CandidateVerifier.decide(candidates, upperScroll: 2178, window: 6)
        #expect(result == OverlapResult(offset: 2178, confidence: 0))
    }

    @Test("完全周期（多个候选都全部吻合、没有被打破的周期）：保留整屏")
    func fullyPeriodicKeepsScreen() {
        let candidates = [V(offset: 418, exactFraction: 1, meanCost: 0, sampledRows: 70),
                          V(offset: 1228, exactFraction: 1, meanCost: 0, sampledRows: 70),
                          V(offset: 2038, exactFraction: 1, meanCost: 0, sampledRows: 60)]
        let result = CandidateVerifier.decide(candidates, upperScroll: 2178, window: 6)
        #expect(result == OverlapResult(offset: 2178, confidence: 0))
    }

    @Test("周期在更大重叠处被打破：选重叠最多的完美候选，并标橙")
    func brokenPeriodPicksLargestPerfectOverlap() {
        let candidates = [V(offset: 418, exactFraction: 0.92, meanCost: 0.6, sampledRows: 74),
                          V(offset: 1228, exactFraction: 1, meanCost: 0, sampledRows: 77),
                          V(offset: 2038, exactFraction: 1, meanCost: 0, sampledRows: 67)]
        let result = CandidateVerifier.decide(candidates, upperScroll: 2178, window: 6)
        #expect(result.offset == 1228)
        #expect(result.confidence < StitchOptions().lowConfidenceThreshold)
    }
}
