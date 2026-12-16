import CoreGraphics
import Testing
@testable import StitchKit

@Suite("裁剪首尾（M4-2）")
struct StitchCropTests {
    @Test("跨图段裁剪得到原长图的相同行，拼缝坐标同步变化")
    func cropsAcrossSeams() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 300, 550, 950])
        let plan = try StitchPlanner.makePlan(fixture.analysis)
        let cropped = StitchCrop(top: 460, bottom: 180).apply(to: plan)
        let image = try CoreGraphicsStitchRenderer().render(cropped, source: InMemoryImageSource(fixture.screenshots))
        let expected = try #require(fixture.expected.cropping(to: CGRect(
            x: 0, y: 460, width: fixture.expected.width, height: fixture.expected.height - 640
        )))
        #expect(PixelCompare.firstDifference(image, expected) == nil)
        #expect(cropped.seams.map(\.index) == [1, 2])
        #expect(cropped.seams.map(\.canvasY) == plan.seams.dropFirst().map { $0.canvasY - 460 })
        #expect(cropped.fixedRegions == .none)
    }

    @Test("裁剪超过画布时保留一行，裁剪首尾的固定区域不丢失坐标")
    func clampsAndRetainsFixedRegions() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 300])
        let plan = try StitchPlanner.makePlan(fixture.analysis)
        let clamped = StitchCrop(top: Int.max, bottom: Int.max).apply(to: plan)
        #expect(clamped.canvasSize.height == 1)
        #expect(clamped.fixedRegions.bottom == 1)
        let cropped = StitchCrop(top: 10, bottom: 8).apply(to: plan)
        #expect(cropped.fixedRegions == FixedRegions(top: 50, bottom: 42))
        #expect(StitchCrop().apply(to: plan) == plan)
    }
}
