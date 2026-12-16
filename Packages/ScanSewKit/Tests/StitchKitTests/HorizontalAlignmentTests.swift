import CoreGraphics
import Foundation
import SharedKit
import Testing
@testable import StitchKit

struct HorizontalAlignmentTests {
    @Test(arguments: [false, true])
    func unevenMacCaptures(withChrome: Bool) async throws {
        let fixed = withChrome ? FixedRegions(top: 58, bottom: 44) : .none
        let fixture = SyntheticScreenshots.make(width: 1320, screenHeight: 680, fixed: fixed,
                                                 contentStarts: [0, 272, 575])
        let origins = [60, 19, 78]
        let widths = [1200, 1236, 1184]
        let inputs = try fixture.screenshots.indices.map { index in
            try #require(fixture.screenshots[index].cropping(to: CGRect(x: origins[index], y: 0,
                                                                       width: widths[index], height: 680)))
        }
        let source = InMemoryImageSource(inputs)
        let pipeline = StitchPipeline()
        let analysis = try await pipeline.analyze(source)
        #expect(analysis.inputGeometry.map(\.globalX) == [0, -41, 18])
        #expect(analysis.inputGeometry.map(\.pairShiftY) == [nil, 272, 303])
        #expect(analysis.inputGeometry.map(\.cropX) == [18, 59, 0])
        #expect(analysis.overlaps.map(\.offset) == [272, 303])
        #expect(analysis.fixedRegions == fixed)
        let plan = try pipeline.plan(analysis)
        #expect(plan.canvasSize == CGSize(width: 1177, height: 1255))
        #expect(plan.seams.allSatisfy { !$0.isLowConfidence })
        let rendered = try pipeline.renderer.render(plan, source: source)
        let expected = try #require(fixture.expected.cropping(to: CGRect(x: 78, y: 0, width: 1177, height: 1255)))
        let matchesReference = PixelCompare.rgba(rendered) == PixelCompare.rgba(expected)
        #expect(matchesReference)
        let region = StitchPlanRegion.rows(30..<330, of: plan)
        let clipped = try pipeline.renderer.render(region, source: source)
        let expectedClip = try #require(expected.cropping(to: CGRect(x: 0, y: 30, width: 1177, height: 300)))
        let clipMatchesReference = PixelCompare.rgba(clipped) == PixelCompare.rgba(expectedClip)
        #expect(clipMatchesReference)

        if withChrome {
            #expect(try JSONDecoder().decode(StitchAnalysis.self, from: JSONEncoder().encode(analysis)) == analysis)
            let encodedPlan = try JSONEncoder().encode(plan)
            #expect(try JSONDecoder().decode(StitchPlan.self, from: encodedPlan) == plan)
            var legacy = try #require(JSONSerialization.jsonObject(with: encodedPlan) as? [String: Any])
            legacy.removeValue(forKey: "inputGeometry")
            let legacyPlan = try JSONDecoder().decode(StitchPlan.self, from: JSONSerialization.data(withJSONObject: legacy))
            #expect(legacyPlan.inputGeometry.isEmpty)

            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: url) }
            try MappedFileStitchRenderer().render(plan, source: source, to: url, format: .png)
            let mapped = try ImageFile.load(url)
            let mappedMatchesReference = PixelCompare.rgba(mapped) == PixelCompare.rgba(expected)
            #expect(mappedMatchesReference)
        }
        if withChrome, let path = ProcessInfo.processInfo.environment["SCANSEW_BUILD18_FIXTURES"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            for (index, input) in inputs.enumerated() {
                try ImageFile.write(input, to: directory.appending(path: "input-\(index).png"), format: .png)
            }
            try ImageFile.write(rendered, to: directory.appending(path: "output.png"), format: .png)
        }
    }

    @Test func retinaAndStandardMixed() async throws {
        let fixture = SyntheticScreenshots.make(width: 480, screenHeight: 380, fixed: .none, contentStarts: [0, 172])
        let retina = try ImageScaling.resize(fixture.screenshots[0], to: CGSize(width: 960, height: 760))
        let source = InMemoryImageSource([retina, fixture.screenshots[1]])
        let analysis = try await StitchPipeline().analyze(source)
        #expect(analysis.inputGeometry.first?.scaledSize == CGSize(width: 480, height: 380))
        #expect(analysis.inputGeometry.last?.pairShiftY == 172)
        #expect(analysis.overlaps.first?.offset == 172)
    }

    @Test func periodicUnevenScreensDoNotDiscardContent() async throws {
        let fixture = SyntheticScreenshots.make(width: 500, screenHeight: 380, fixed: .none,
                                                 contentStarts: [0, 140], periodic: (0..<520, 70))
        let cropped = try #require(fixture.screenshots[1].cropping(to: CGRect(x: 25, y: 0, width: 450, height: 380)))
        let source = InMemoryImageSource([fixture.screenshots[0], cropped])
        let analysis = try await StitchPipeline().analyze(source)
        #expect(analysis.overlaps == [OverlapResult(offset: 380, confidence: 0)])
    }

    @Test func unrelatedAndSolidCapturesKeepEveryRow() async throws {
        let wide = SyntheticScreenshots.make(width: 720, screenHeight: 320, fixed: .none, contentStarts: [0]).screenshots[0]
        let narrow = SyntheticScreenshots.drawImage(width: 170, height: 280) { context in
            context.setFillColor(gray: 0.8, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 170, height: 280))
        }
        let source = InMemoryImageSource([wide, narrow])
        let pipeline = StitchPipeline()
        let analysis = try await pipeline.analyze(source)
        #expect(analysis.overlaps == [OverlapResult(offset: 320, confidence: 0)])
        let plan = try pipeline.plan(analysis)
        #expect(plan.canvasSize == CGSize(width: 720, height: 600))
        #expect(plan.seams.first?.isLowConfidence == true)
        #expect(try pipeline.renderer.render(plan, source: source).height == 600)
    }
}
