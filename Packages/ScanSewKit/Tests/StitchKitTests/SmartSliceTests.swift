import CoreGraphics
import Testing
@testable import StitchKit

@Suite("避开文字行的长图切片（M4-3）")
struct SmartSliceTests {
    @Test("优先在邻近空白处分割，拼回后的每一行与原图一致")
    func usesNearbyBlank() throws {
        let image = makePage(blank: 231..<241)
        let (plan, source) = try makeInput(image)
        let slices = try ImageSlicer.smartPlans(plan, source: source, maxSliceHeight: 280)
        #expect(slices.map(\.canvasSize.height) == [239, 261])
        #expect(slices.allSatisfy { $0.canvasSize.height <= 280 })
        var start = 0
        for slice in slices {
            let actual = try CoreGraphicsStitchRenderer().render(slice, source: source)
            let expected = try #require(image.cropping(to: CGRect(x: 0, y: start, width: image.width, height: actual.height)))
            #expect(PixelCompare.firstDifference(actual, expected) == nil)
            start += actual.height
        }
        #expect(start == image.height)
    }

    @Test("密排文字没有空白时保持均分，单图低于上限时跳过检测")
    func fallsBackForDenseContent() throws {
        let (plan, source) = try makeInput(makePage(blank: 0..<0))
        let slices = try ImageSlicer.smartPlans(plan, source: source, maxSliceHeight: 280)
        #expect(slices.map(\.canvasSize.height) == [250, 250])
        #expect(try ImageSlicer.smartPlans(plan, source: source, maxSliceHeight: 500) == [plan])
    }

    private func makeInput(_ image: CGImage) throws -> (StitchPlan, InMemoryImageSource) {
        let analysis = StitchAnalysis(
            imageSizes: [CGSize(width: image.width, height: image.height)], fixedRegions: .none, overlaps: []
        )
        return (try StitchPlanner.makePlan(analysis), InMemoryImageSource([image]))
    }

    private func makePage(blank: Range<Int>) -> CGImage {
        SyntheticScreenshots.drawImage(width: 180, height: 500) { context in
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 180, height: 500))
            context.setFillColor(gray: 0, alpha: 1)
            for x in stride(from: 8, to: 180, by: 12) {
                context.fill(CGRect(x: x, y: 0, width: 4, height: 500))
            }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 500 - blank.upperBound, width: 180, height: blank.count))
        }
    }
}
