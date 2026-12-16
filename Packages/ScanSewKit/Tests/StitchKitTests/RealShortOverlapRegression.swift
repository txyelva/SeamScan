import Foundation
import Testing
@testable import StitchKit

@Test("24 像素的真实短重叠无法可信对齐时保留整屏")
func realShortOverlapDoesNotDropRows() async throws {
    var directory = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { directory.deleteLastPathComponent() }
    directory.append(path: "docs/repros/m1-short-overlap")
    let source = FileImageSource([
        directory.appending(path: "short-overlap-00.png"),
        directory.appending(path: "short-overlap-01.png"),
    ])
    let analysis = try await StitchPipeline().analyze(source)
    #expect(analysis.fixedRegions == FixedRegions(top: 342, bottom: 102))
    let first = try #require(analysis.overlaps.first)
    #expect(first.confidence == 0)
    #expect(first.offset == 2178)
}
