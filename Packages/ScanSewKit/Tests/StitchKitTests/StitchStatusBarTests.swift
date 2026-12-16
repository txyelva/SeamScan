import CoreGraphics
import Testing
@testable import StitchKit

@Suite("清理状态栏（M4-4）")
struct StitchStatusBarTests {
    @Test("仅改变可信状态栏区域，适配亮色和暗色画面", arguments: [0.12, 0.92])
    func keepsDocumentPixels(gray: Double) throws {
        let width = 1206, height = 2622
        let source = SyntheticScreenshots.drawImage(width: width, height: height) { ctx in
            ctx.setFillColor(gray: gray, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 100, y: height - 120, width: 40, height: 16))
            ctx.fill(CGRect(x: 0, y: height - 165, width: width, height: 14))
        }
        let size = CGSize(width: width, height: height)
        let plan = try StitchPlanner.makePlan(StitchAnalysis(
            imageSizes: [size], fixedRegions: FixedRegions(top: 168), overlaps: []
        ))
        let bar = try #require(StitchStatusBar(sourceSize: size, fixedTop: 168))
        let edited = StitchRedactedSource(
            plan: plan, source: InMemoryImageSource([source]), redactions: [], statusBar: bar
        )
        let output = try edited.image(rows: 0..<200)
        let status = CGRect(x: 80, y: 30, width: 160, height: 100)
        let below = CGRect(x: 0, y: 150, width: width, height: 50)
        #expect(PixelCompare.firstDifference(
            try #require(source.cropping(to: status)), try #require(output.cropping(to: status))
        ) != nil)
        #expect(PixelCompare.firstDifference(
            try #require(source.cropping(to: below)), try #require(output.cropping(to: below))
        ) == nil)
        #expect(StitchStatusBar(sourceSize: size, fixedTop: 149) == nil)
        #expect(StitchStatusBar(sourceSize: size, fixedTop: 168, croppedTop: 150) == nil)
        #expect(StitchStatusBar(sourceSize: CGSize(width: 800, height: 3000), fixedTop: 300) == nil)
    }
}
