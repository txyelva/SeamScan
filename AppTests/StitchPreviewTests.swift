import ScanSewAppCore
import CoreGraphics
import Foundation
import StitchKit
import Synchronization
import Testing
@testable import ScanSew

@MainActor
struct StitchPreviewTests {
    @Test func hundredScreenPlanRendersOnlyRequestedTilesAtEitherResolution() async throws {
        let size = CGSize(width: 1440, height: 3120)
        let analysis = StitchAnalysis(
            imageSizes: Array(repeating: size, count: 100),
            fixedRegions: FixedRegions(top: 100, bottom: 100),
            overlaps: Array(repeating: OverlapResult(offset: 1500, confidence: 1), count: 99)
        )
        let plan = try StitchPlanner.makePlan(analysis)
        let overviewWidth = StitchPreviewTile.targetPixelWidth(viewWidth: 440, displayScale: 3, imageWidth: Int(size.width))
        let overview = StitchPreviewTile.make(from: plan, pixelWidth: overviewWidth)
        let detail = StitchPreviewTile.make(from: plan, pixelWidth: Int(size.width))
        #expect(overview.count == 198)
        #expect(overview.map(\.plan.canvasSize.height).reduce(0, +) == plan.canvasSize.height)
        #expect(overview.map(\.id) == detail.map(\.id))

        let source = try ObservedImageSource(count: 100, size: size)
        let renderer = StitchPreviewRenderer(source: source, workspace: nil)
        let small = try await renderer.render(overview[100])
        let large = try await renderer.render(detail[100])
        #expect(small.width == 1320)
        #expect(small.height == 704)
        #expect(large.width == 1440)
        #expect(large.height == 768)
        let expectedReads = detail[100].plan.segments.map(\.sourceIndex)
        #expect(Set(source.reads) == Set(expectedReads))
        #expect(source.reads.count <= expectedReads.count * 2)
        #expect(expectedReads.allSatisfy { $0 > 0 && $0 < 99 })
    }

    @Test func fitWidthRoundsUpAndDoesNotUpscaleNarrowImages() {
        #expect(StitchPreviewTile.targetPixelWidth(viewWidth: 400.25, displayScale: 3, imageWidth: 1440) == 1201)
        #expect(StitchPreviewTile.targetPixelWidth(viewWidth: 440, displayScale: 3, imageWidth: 1179) == 1179)
        #expect(StitchPreviewTile.targetPixelWidth(viewWidth: 0, displayScale: 3, imageWidth: 1179) == 1)
    }

    @Test func seamRequestRendersOnlyAdjacentImagesAtPhysicalPixelWidth() async throws {
        let pixelWidth = StitchPreviewTile.targetPixelWidth(viewWidth: 440, displayScale: 3, imageWidth: 1440)
        #expect(pixelWidth == 1320)
        #expect(StitchPreviewTile.targetPixelWidth(viewWidth: 440, displayScale: 3, imageWidth: 1179) == 1179)

        let source = try ObservedImageSource(count: 100, size: CGSize(width: 1440, height: 3120))
        let renderer = StitchPreviewRenderer(source: source, workspace: nil)
        let images = try await renderer.seamImages(49, pixelWidth: pixelWidth)
        #expect(source.reads == [49, 50])
        #expect(images.entries.count == 2)
        for entry in images.entries.values {
            #expect(entry.image.width == 1320)
            #expect(entry.image.height == 2860)
            #expect(entry.sourceHeight == 3120)
        }
    }

    @Test func detailTilePreservesPixelRowsAcrossSeam() async throws {
        let size = CGSize(width: 24, height: 1200)
        let analysis = StitchAnalysis(
            imageSizes: [size, size],
            fixedRegions: .none,
            overlaps: [OverlapResult(offset: 500, confidence: 1)]
        )
        let plan = try StitchPlanner.makePlan(analysis)
        let source = try ObservedImageSource(count: 2, size: size)
        let renderer = StitchPreviewRenderer(source: source, workspace: nil)
        let tile = StitchPreviewTile.make(from: plan, top: StitchPreviewTile.tileHeight, pixelWidth: Int(size.width))
        _ = try await renderer.seamImages(0, pixelWidth: Int(size.width))
        let result = try await renderer.render(tile)
        #expect(source.reads == [0, 1])

        _ = try await renderer.seamImages(0, pixelWidth: 12)
        let fallback = try await renderer.render(tile)
        #expect(source.reads == [0, 1, 0, 1, 0, 1])

        let expected = try CoreGraphicsStitchRenderer().render(tile.plan, source: source)
        let actualData = try #require(result.dataProvider?.data)
        let fallbackData = try #require(fallback.dataProvider?.data)
        let expectedData = try #require(expected.dataProvider?.data)
        #expect(actualData as Data == expectedData as Data)
        #expect(fallbackData as Data == expectedData as Data)
        #expect(tile.plan.segments.count == 2)
    }
    @Test func releasingAnAdjustedSeamReusesTheRetinaSourcesAndRendersTheNewRows() async throws {
        let size = CGSize(width: 96, height: 1200)
        let analysis = StitchAnalysis(
            imageSizes: [size, size],
            fixedRegions: .none,
            overlaps: [OverlapResult(offset: 550, confidence: 1)]
        )
        let automatic = try StitchPlanner.makePlan(analysis)
        let adjusted = try StitchPlanner.makePlan(
            analysis, cuts: [0: SeamCut(upperEnd: 811, lowerStart: 233)]
        )
        let source = try ObservedImageSource(count: 2, size: size)
        let renderer = StitchPreviewRenderer(source: source, workspace: nil)
        let pixelWidth = StitchPreviewTile.targetPixelWidth(viewWidth: 32, displayScale: 3, imageWidth: 96)
        let images = try await renderer.seamImages(0, pixelWidth: pixelWidth)
        let top = StitchPreviewTile.tileHeight
        let originalTile = StitchPreviewTile.make(from: automatic, top: top, pixelWidth: pixelWidth)
        let adjustedTile = StitchPreviewTile.make(from: adjusted, top: top, pixelWidth: pixelWidth)
        #expect(adjustedTile.plan.segments.map(\.sourceRect.minY) == [768, 233])
        #expect(adjustedTile.plan.segments.map(\.destinationY) == [0, 43])

        let originalImage = try await renderer.render(originalTile)
        let adjustedImage = try await renderer.render(adjustedTile)
        let direct = try StitchCanvasRegion.render(adjustedTile.plan, width: pixelWidth) { index in
            try #require(images.entries[index]).image
        }
        let originalPixels = try #require(originalImage.dataProvider?.data) as Data
        let adjustedPixels = try #require(adjustedImage.dataProvider?.data) as Data
        let directPixels = try #require(direct.dataProvider?.data) as Data
        #expect(adjustedPixels != originalPixels)
        #expect(adjustedPixels == directPixels)
        #expect(source.reads == [0, 1])
    }

}

private final class ObservedImageSource: StitchImageSource {
    let count: Int
    private let images: [CGImage]
    private let log = Mutex<[Int]>([])

    var reads: [Int] { log.withLock { $0 } }

    init(count: Int, size: CGSize) throws {
        self.count = count
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        images = try [0.25, 0.75].map { color in
            context.setFillColor(red: color, green: 0.5, blue: 0.125, alpha: 1)
            for row in stride(from: 0, to: Int(size.height), by: 4) {
                context.setAlpha(row.isMultiple(of: 8) ? 0.5 : 1)
                context.fill(CGRect(x: 0, y: row, width: Int(size.width), height: 4))
            }
            return try #require(context.makeImage())
        }
    }

    func pixelSize(at index: Int) throws -> CGSize {
        CGSize(width: images[0].width, height: images[0].height)
    }

    func image(at index: Int) throws -> CGImage {
        log.withLock { $0.append(index) }
        return images[index % images.count]
    }

    func analysisImage(at index: Int, width: Int) throws -> CGImage { try image(at: index) }
}
