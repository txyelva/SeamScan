import CoreGraphics
import Foundation
import StitchKit

public nonisolated struct StitchRecentPreview: Sendable {
    public let workspace: StitchWorkspace
    public let images: [PickedImage]
    public let analysis: StitchAnalysis
    public let plan: StitchPlan
    public let options: StitchOptions

    public init(workspace: StitchWorkspace, images: [PickedImage], analysis: StitchAnalysis,
                plan: StitchPlan, options: StitchOptions) {
        self.workspace = workspace
        self.images = images
        self.analysis = analysis
        self.plan = plan
        self.options = options
    }

    @concurrent
    public static func prepare(
        images: [PickedImage?], workspace: StitchWorkspace, pipeline: StitchPipeline, options: StitchOptions
    ) async throws -> Self? {
        var widths = images.map { image in
            image.flatMap { try? FileImageSource([$0.fileURL]).pixelSize(at: 0) }.map { Int($0.width) }
        }
        var best: Self?
        var start = 0
        while start < images.count {
            try Task.checkCancellation()
            guard let width = widths[start] else {
                start += 1
                continue
            }
            var end = start + 1
            while end < widths.count, widths[end] == width { end += 1 }
            let run = start..<end
            start = end
            guard run.count >= max(2, best?.images.count ?? 0) else { continue }
            let candidates = images[run].compactMap { $0 }
            let source = FileImageSource(candidates.map(\.fileURL))
            guard let analysis = try? await pipeline.analyze(source, options: options) else {
                try Task.checkCancellation()
                // A local file with a valid header may still fail to decode. Retry the intact runs around it.
                for offset in candidates.indices where (try? source.image(at: offset)) == nil {
                    widths[run.lowerBound + offset] = nil
                    start = run.lowerBound
                }
                continue
            }
            guard let range = longestConnectedRun(analysis, options: options), range.count >= (best?.images.count ?? 2) else { continue }
            let chosen = StitchAnalysis(
                imageSizes: Array(analysis.imageSizes[range]), fixedRegions: analysis.fixedRegions,
                overlaps: Array(analysis.overlaps[range.lowerBound..<(range.upperBound - 1)]),
                sideRails: analysis.sideRails
            )
            let plan = try StitchPlanner.makePlan(chosen, railMode: options.sideRailMode,
                                                  lowConfidenceThreshold: options.lowConfidenceThreshold)
            best = Self(workspace: workspace, images: Array(candidates[range]), analysis: chosen, plan: plan, options: options)
        }
        try Task.checkCancellation()
        if let best {
            let retained = Set(best.images.map(\.fileURL))
            for image in images.compactMap({ $0 }) where !retained.contains(image.fileURL) {
                try? FileManager.default.removeItem(at: image.fileURL)
            }
        }
        return best
    }

    public static func longestConnectedRun(_ analysis: StitchAnalysis, options: StitchOptions) -> Range<Int>? {
        var start = 0
        var best: Range<Int>?
        let fixed = analysis.fixedRegions.top + analysis.fixedRegions.bottom
        for (index, match) in analysis.overlaps.enumerated() {
            let upperHeight = Int(analysis.imageSizes[index].height) - fixed
            let lowerHeight = Int(analysis.imageSizes[index + 1].height) - fixed
            let overlap = min(upperHeight - match.offset, lowerHeight)
            guard match.offset > 0, overlap >= options.minimumOverlap,
                  match.confidence >= options.lowConfidenceThreshold else {
                start = index + 1
                continue
            }
            let range = start..<(index + 2)
            if range.count >= (best?.count ?? 2) { best = range }
        }
        return best
    }
}
