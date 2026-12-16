import CoreGraphics
import Foundation
import SharedKit
import Testing
@testable import StitchKit

@Suite("长图打码（M4-1）")
struct StitchRedactionTests {
    @Test("两种效果都覆盖跨图块的涂抹，笔画之外不改像素", arguments: StitchRedaction.Kind.allCases)
    func redactsAcrossTiles(kind: StitchRedaction.Kind) throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 300, 550, 950])
        let plan = try StitchPlanner.makePlan(fixture.analysis)
        let redacted = StitchRedactedSource(
            plan: plan, source: InMemoryImageSource(fixture.screenshots),
            redactions: [StitchRedaction(kind: kind, points: [CGPoint(x: 150, y: 740), CGPoint(x: 150, y: 795)], radius: 24)]
        )
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "redacted.png")
        try MappedFileStitchRenderer(scratchDirectory: directory)
            .render(redacted.plan, source: redacted, to: url, format: .png)
        let result = try ImageFile.load(url)
        #expect(result.height == fixture.expected.height)
        for y in [746, 778] {
            let masked = CGRect(x: 140, y: y, width: 20, height: 10)
            let untouched = CGRect(x: 20, y: y, width: 80, height: 10)
            let originalMask = try #require(fixture.expected.cropping(to: masked))
            let resultMask = try #require(result.cropping(to: masked))
            let originalOutside = try #require(fixture.expected.cropping(to: untouched))
            let resultOutside = try #require(result.cropping(to: untouched))
            #expect(PixelCompare.firstDifference(originalMask, resultMask) != nil)
            #expect(PixelCompare.firstDifference(originalOutside, resultOutside) == nil)
        }
    }
}
