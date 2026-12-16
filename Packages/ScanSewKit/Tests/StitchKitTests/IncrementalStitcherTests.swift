import Foundation
import SharedKit
import Testing
@testable import StitchKit

@Suite("录屏逐帧拼接（M3-1）")
struct IncrementalStitcherTests {
    @Test("30 fps 滚动及静止帧，保留完整尾段并逐像素还原")
    func scrollingSequence() throws {
        let offsets = Array(stride(from: 0, through: 360, by: 9)) + [365, 365, 365]
        let fixture = SyntheticScreenshots.make(
            width: 160, screenHeight: 260, fixed: FixedRegions(top: 28, bottom: 22),
            contentStarts: offsets
        )
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stitcher = KeyframeStitcher(workingDirectory: directory)
        for (index, frame) in fixture.screenshots.enumerated() {
            let decision = try stitcher.append(frame: frame, timestamp: Double(index) / 30)
            #expect(decision != .lostTrack)
        }
        try stitcher.appendFinal(frame: try #require(fixture.screenshots.last))

        let result = try stitcher.finish()
        #expect(result.keyframeURLs.count < fixture.screenshots.count / 2)
        #expect(result.analysis.fixedRegions == fixture.fixed)
        let plan = try StitchPlanner.makePlan(result.analysis)
        let rendered = try CoreGraphicsStitchRenderer().render(plan, source: FileImageSource(result.keyframeURLs))
        #expect(PixelCompare.firstDifference(rendered, fixture.expected) == nil)
    }

    @Test("丢失重叠时整段保留并标橙")
    func preservesLostTrack() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 600])
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stitcher = KeyframeStitcher(workingDirectory: directory, overlapDetector: NoOverlap())
        #expect(try stitcher.append(frame: fixture.screenshots[0], timestamp: 0) == .keyframe(index: 0))
        #expect(try stitcher.append(frame: fixture.screenshots[1], timestamp: 1) == .lostTrack)

        let result = try stitcher.finish()
        #expect(result.analysis.overlaps == [OverlapResult(offset: 490, confidence: 0)])
        #expect(result.keyframeURLs.count == 2)
        #expect(try StitchPlanner.makePlan(result.analysis).seams.first?.isLowConfidence == true)
    }

    private struct NoOverlap: OverlapDetecting {
        func detectOverlap(
            upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, minimumOverlap: Int
        ) throws -> OverlapResult {
            OverlapResult(offset: upper.height - fixed.top - fixed.bottom, confidence: 0)
        }
    }
}
