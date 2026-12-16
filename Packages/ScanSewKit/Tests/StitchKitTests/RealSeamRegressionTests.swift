import Foundation
import Testing
@testable import StitchKit

/// 真实截图回归（样本见 docs/repros/m1-real-seams/README.md）。
/// 核心约束：偏移量不能小于真实值（小了就会丢内容）；无法确定时必须标橙。
@Suite("真实拼缝回归")
struct RealSeamRegressionTests {
    static let tolerance = 3

    func analyze(_ names: [String]) async throws -> StitchAnalysis {
        var directory = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { directory.deleteLastPathComponent() }
        directory.append(path: "docs/repros/m1-real-seams")
        return try await StitchPipeline().analyze(FileImageSource(names.map { directory.appending(path: $0) }))
    }

    @Test("每 810 px 完全重复的列表：不丢内容，并标橙")
    func repeatedListKeepsContent() async throws {
        let analysis = try await analyze(["repeated-list-00.png", "repeated-list-01.png"])
        let seam = try #require(analysis.overlaps.first)
        #expect(seam.offset >= 1228 - Self.tolerance, "offset \(seam.offset) 小于真实值 1228，会丢内容")
        #expect(seam.confidence < StitchOptions().lowConfidenceThreshold)
    }

    @Test("负对照：设置首页的真实对齐保持不变")
    func settingsHomeAlignmentsPreserved() async throws {
        let analysis = try await analyze((0...3).map { "settings-home-0\($0).png" })
        let truth = [618, 625, 213]
        for (i, seam) in analysis.overlaps.enumerated() {
            #expect(abs(seam.offset - truth[i]) <= Self.tolerance, "第 \(i + 1) 条：\(seam.offset) ≠ \(truth[i])")
        }
        // 第 3 条在修复前就是高置信度，不能变成误报
        #expect(analysis.overlaps[2].confidence >= StitchOptions().lowConfidenceThreshold)
    }

    @Test("Safari 文章：原图验证找回真实重叠")
    func safariArticleFindsOverlap() async throws {
        let analysis = try await analyze(["safari-article-00.png", "safari-article-01.png"])
        let seam = try #require(analysis.overlaps.first)
        #expect(abs(seam.offset - 1176) <= Self.tolerance, "offset \(seam.offset) ≠ 1176")
    }
}
