import CoreGraphics
import Testing
@testable import StitchKit

/// 规划器 + 渲染器已实现，这组测试应当一直通过。
@Suite("拼接方案与渲染")
struct StitchPlannerTests {
    let renderer = CoreGraphicsStitchRenderer()

    @Test func manualLowerCutCannotPushTheNextAutomaticSeam() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 200, 400])
        let automatic = try StitchPlanner.makePlan(fixture.analysis)
        let first = try #require(automatic.cut(at: 0))
        let next = try #require(automatic.cut(at: 1))
        for requestedStart in [0, next.upperEnd + 100] {
            let edited = try StitchPlanner.makePlan(fixture.analysis, cuts: [
                0: SeamCut(upperEnd: first.upperEnd, lowerStart: requestedStart)
            ])
            #expect(edited.cut(at: 1) == next)
            #expect(edited.cut(at: 0)?.lowerStart == min(requestedStart, next.upperEnd - 1))
            let middle = try #require(edited.segments.first { $0.sourceIndex == 1 })
            let lower = try #require(edited.segments.first { $0.sourceIndex == 2 })
            #expect(middle.sourceRect.height >= 1)
            #expect(middle.destinationY + Int(middle.sourceRect.height) == lower.destinationY)
            #expect(lower.sourceRect.minY == CGFloat(next.lowerStart))
        }
    }

    @Test("已知偏移量时，拼出的长图与原页面逐像素一致")
    func reconstructsPageFromKnownOffsets() throws {
        let fixture = SyntheticScreenshots.make()
        let plan = try StitchPlanner.makePlan(fixture.analysis)
        let output = try renderer.render(plan, source: InMemoryImageSource(fixture.screenshots))
        #expect(PixelCompare.firstDifference(output, fixture.expected) == nil)
        #expect(plan.seams.count == fixture.screenshots.count - 1)
    }

    @Test("拼缝切换位置不影响结果（重叠区内容相同）", arguments: [0.0, 0.25, 1.0])
    func cutPositionDoesNotChangeOutput(cut: Double) throws {
        let fixture = SyntheticScreenshots.make()
        let overrides = Dictionary(uniqueKeysWithValues: (0..<fixture.offsets.count).map { ($0, SeamOverride(cutPosition: cut)) })
        let plan = try StitchPlanner.makePlan(fixture.analysis, overrides: overrides)
        let output = try renderer.render(plan, source: InMemoryImageSource(fixture.screenshots))
        #expect(PixelCompare.firstDifference(output, fixture.expected) == nil)
    }

    @Test("没有固定栏也能正确拼接")
    func worksWithoutFixedRegions() throws {
        let fixture = SyntheticScreenshots.make(fixed: .none)
        let plan = try StitchPlanner.makePlan(fixture.analysis)
        let output = try renderer.render(plan, source: InMemoryImageSource(fixture.screenshots))
        #expect(PixelCompare.firstDifference(output, fixture.expected) == nil)
    }

    @Test("单张图输出原图")
    func singleImage() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0])
        let plan = try StitchPlanner.makePlan(fixture.analysis)
        #expect(plan.canvasSize == CGSize(width: 300, height: 600))
        #expect(plan.seams.isEmpty)
    }

    @Test("手动修正偏移量后置信度视为 1，低置信度标记消失")
    func overrideClearsLowConfidence() throws {
        var analysis = SyntheticScreenshots.make().analysis
        analysis.overlaps[0].confidence = 0.2
        #expect(try StitchPlanner.makePlan(analysis).seams[0].isLowConfidence)
        let fixed = try StitchPlanner.makePlan(analysis, overrides: [0: SeamOverride(offset: analysis.overlaps[0].offset)])
        #expect(fixed.seams[0].isLowConfidence == false)
    }

    @Test("宽度不一致时报错")
    func mismatchedWidths() {
        let analysis = StitchAnalysis(
            imageSizes: [CGSize(width: 300, height: 600), CGSize(width: 320, height: 600)],
            fixedRegions: .none,
            overlaps: [OverlapResult(offset: 100, confidence: 1)]
        )
        #expect(throws: StitchError.mismatchedWidths) { try StitchPlanner.makePlan(analysis) }
    }
}

@Suite("长图切片")
struct ImageSlicerTests {
    @Test("均分切片覆盖整张图且不超过限高")
    func evenSlices() {
        let rects = ImageSlicer.sliceRects(canvasSize: CGSize(width: 100, height: 2500), maxSliceHeight: 1000)
        #expect(rects.count == 3)
        #expect(rects.allSatisfy { $0.height <= 1000 })
        #expect(rects.reduce(0) { $0 + $1.height } == 2500)
    }
}
