import CoreGraphics
import Foundation
import ScanSewAppCore
import SharedKit
import StitchKit
import Testing

@MainActor
struct StitchEditorFileTests {
    @Test func singleScreenshotFrameFollowsCropAndLeavesSlicesUnframed() async throws {
        let folder = try #require(Bundle.module.resourceURL?.appending(path: "Fixtures"))
        let model = StitchEditorModel(input: .localFiles([folder.appending(path: "input-0.png")]))
        await model.start(pipeline: StitchPipeline(), options: StitchOptions())
        #expect(model.phase == .editing)
        #expect(!model.canOpenSeamEditor)
        #expect(model.screenshotFrame == .plain)
        model.setCrop(StitchCrop(top: 10, bottom: 20))
        let size = try #require(model.plan?.canvasSize)
        model.setScreenshotFrame(.window)
        let expected = ScreenshotFrame.window.layout(for: size).size
        let files = try #require(await model.prepareShare(format: .png))
        defer { model.removeExportFiles(files) }
        let output = try ImageFile.load(files[0])
        #expect(CGSize(width: output.width, height: output.height) == expected)
        let slices = try #require(await model.prepareShare(format: .png, sliceHeight: 200))
        defer { model.removeExportFiles(slices) }
        let images = try slices.map { try ImageFile.load($0) }
        #expect(images.allSatisfy { $0.width == Int(size.width) && $0.height <= 200 })
        #expect(images.reduce(0) { $0 + $1.height } == Int(size.height))
        #expect(model.screenshotFrame == .window)
    }

    // Same geometry and seed as HorizontalAlignmentTests.unevenMacCaptures.
    @Test func unequalWidthsFromDiskThroughEditedPNG() async throws {
        let folder = try #require(Bundle.module.resourceURL?.appending(path: "Fixtures"))
        let model = StitchEditorModel(input: .localFiles([folder]))
        let pipeline = StitchPipeline()
        await model.start(pipeline: pipeline, options: StitchOptions())

        #expect(model.phase == .editing)
        let analysis = try #require(model.analysis)
        #expect(analysis.inputGeometry.map(\.globalX) == [0, -41, 18])
        #expect(analysis.overlaps.map(\.offset) == [272, 303])
        #expect(model.plan?.canvasSize == CGSize(width: 1177, height: 1255))

        model.openSeamEditor()
        model.focusSeam(0)
        let original = try #require(model.focusedSeamCut(0))
        model.dragSeam(0, side: .lower, translation: -9, pointsPerPixel: 1)
        model.finishSeamDrag(index: 0, side: .lower)
        #expect(model.focusedSeamCut(0)?.lowerStart == original.lowerStart + 9)
        model.undoSeamAdjustment(0)
        #expect(model.focusedSeamCut(0) == original)
        model.dragSeam(0, side: .lower, translation: -9, pointsPerPixel: 1)
        model.finishSeamDrag(index: 0, side: .lower)
        model.closeSeamEditor()

        model.setCrop(StitchCrop(top: 13, bottom: 17))
        let baseline = try #require(await model.prepareShare(format: .png))
        defer { model.removeExportFiles(baseline) }
        let baselineData = try Data(contentsOf: baseline[0])
        let baselineImage = try ImageFile.load(baseline[0])
        #expect(baselineImage.width == 1177)
        #expect(baselineImage.height == 1255 - 9 - 13 - 17)

        let region = CGRect(x: 80, y: 130, width: 240, height: 110)
        model.addRedaction(StitchRedaction(kind: .mosaic, rectangle: region))
        #expect(model.visibleRedactions == [StitchRedaction(kind: .mosaic, rectangle: region)])
        let redacted = try #require(await model.prepareShare(format: .png))
        defer { model.removeExportFiles(redacted) }
        let redactedImage = try ImageFile.load(redacted[0])
        #expect(redactedImage.width == baselineImage.width)
        #expect(redactedImage.height == baselineImage.height)
        #expect(try Data(contentsOf: redacted[0]) != baselineData)
        let slices = try #require(await model.prepareShare(format: .png, sliceHeight: 400))
        defer { model.removeExportFiles(slices) }
        let heights = try slices.map { try ImageFile.load($0).height }
        #expect(heights.count > 1)
        #expect(heights.allSatisfy { $0 <= 400 })
        #expect(heights.reduce(0, +) == redactedImage.height)
        model.undoRedaction()
        #expect(model.redactions.isEmpty)
    }
}
