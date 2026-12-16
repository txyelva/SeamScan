import ScanSewAppCore
import CoreGraphics
import Foundation
import PhotosUI
import SharedKit
import StitchKit
import SwiftUI
import Testing
@testable import ScanSew

@MainActor
struct StitchEditorTests {
    @Test func sortsByCaptureDateAndKeepsSelectionWhenDatesAreUnavailable() {
        let earlier = Date(timeIntervalSince1970: 100)
        let later = Date(timeIntervalSince1970: 200)
        #expect(PhotoImport.captureOrder([later, earlier, earlier]) == [1, 2, 0])
        #expect(PhotoImport.captureOrder([later, nil, earlier]) == [0, 1, 2])
        #expect(PhotoImport.captureOrder([]).isEmpty)
    }

    @Test func importsAtMostFourAtOnceAndPreservesOrder() async throws {
        let probe = ImportProbe()
        let output = try await PhotoImport.map(Array(0..<12)) { _, value in
            await probe.enter()
            try await Task.sleep(for: .milliseconds(15 + 5 * (3 - value % 4)))
            await probe.leave()
            return value
        }
        #expect(output == Array(0..<12))
        #expect(await probe.peak == 4)
        #expect(await probe.active == 0)
    }

    @Test func editorDetectsAndReplansAfterDragAndCut() async throws {
        let model = StitchEditorModel()
        let image = try sampleImage()
        var options = StitchOptions()
        options.detectFixedRegions = false
        await model.start(pipeline: pipeline, options: options) {
            #expect(model.phase == .loading)
            return InMemoryImageSource([image, image])
        }

        #expect(model.phase == .editing)
        #expect(model.lowConfidenceCount == 1)
        let seam = try #require(model.plan?.seams.first)
        #expect(seam.overlap.offset == 120)
        model.moveSeam(seam, translation: -15, pointsPerPixel: 0.5)
        #expect(model.overrides[0]?.offset == 90)
        #expect(model.plan?.canvasSize.height == 210)
        #expect(model.lowConfidenceCount == 0)
        model.changeCut(0, position: 1)
        #expect(model.overrides[0]?.offset == 90)
        #expect(model.plan?.seams.first?.canvasY == 120)
        model.resetSeam(0)
        #expect(model.lowConfidenceCount == 1)
        #expect(model.phase == .editing)

        #expect(StitchEditorModel.draggedOffset(startingAt: 90, translation: -100, pointsPerPixel: 0.5, scrollHeight: 120) == 0)
        #expect(StitchEditorModel.draggedOffset(startingAt: 90, translation: 100, pointsPerPixel: 0.5, scrollHeight: 120) == 120)
    }

    @Test func automaticPreviewChoosesTheLongestUnbrokenRun() {
        let confirmed = OverlapResult(offset: 60, confidence: 0.96)
        let uncertain = OverlapResult(offset: 60, confidence: 0.59)
        let disconnected = OverlapResult(offset: 120, confidence: 1)
        let duplicate = OverlapResult(offset: 0, confidence: 1)
        let tooShort = OverlapResult(offset: 95, confidence: 1)
        func choose(_ matches: [OverlapResult]) -> Range<Int>? {
            let analysis = StitchAnalysis(
                imageSizes: Array(repeating: CGSize(width: 120, height: 120), count: matches.count + 1),
                fixedRegions: .none, overlaps: matches
            )
            return StitchRecentPreview.longestConnectedRun(analysis, options: StitchOptions())
        }

        #expect(choose([confirmed, confirmed, disconnected, confirmed]) == 0..<3)
        #expect(choose([confirmed, uncertain, confirmed, confirmed]) == 2..<5)
        #expect(choose([confirmed, duplicate, confirmed]) == 2..<4)
        #expect(choose([duplicate, tooShort, uncertain, disconnected]) == nil)
    }

    @Test func claimedScreenshotGroupStaysHandledWhenItsNewestScreenshotIsDeleted() {
        let handled = ["one", "two", "three"].joined(separator: "\n")
        #expect(PhotoImport.newScreenshotGroup(["one", "two", "three"], after: "three", handledGroup: handled).isEmpty)
        #expect(PhotoImport.newScreenshotGroup(["one", "two"], after: "three", handledGroup: handled).isEmpty)
        #expect(PhotoImport.newScreenshotGroup(["two", "four", "five"], after: "three", handledGroup: handled) == ["four", "five"])
        let twoBursts = PhotoImport.recordingScreenshotGroup(["four", "five"], after: handled)
        #expect(PhotoImport.newScreenshotGroup(["one", "two"], after: "five", handledGroup: twoBursts).isEmpty)
    }

    @Test func seamModesRequireAVisibleSeamAndCancelUnfinishedDrags() async throws {
        let model = StitchEditorModel()
        let image = try sampleImage()
        var options = StitchOptions()
        options.detectFixedRegions = false
        await model.start(pipeline: pipeline, options: options) { InMemoryImageSource([image, image]) }
        let automatic = try #require(model.plan)
        #expect(model.seamMode == .browsing)
        #expect(model.canOpenSeamEditor)
        model.focusSeam(0)
        model.dragSeam(0, side: .upper, translation: 10, pointsPerPixel: 0.5)
        #expect(model.seamMode == .browsing)
        #expect(model.plan == automatic)
        model.openSeamEditor()
        #expect(model.seamMode == .overview)
        #expect(await model.prepareShare(format: .png) == nil)
        model.focusSeam(1)
        #expect(model.seamMode == .overview)
        model.focusSeam(0)
        #expect(model.seamMode == .focused(0))
        model.dragSeam(0, side: .upper, translation: 10, pointsPerPixel: 0.5)
        #expect(model.plan != automatic)
        model.finishSeamFocus()
        #expect(model.plan == automatic)
        #expect(model.draggedSeam == nil)
        #expect(model.seamMode == .overview)
        #expect(!model.canUndoSeamAdjustment(0))
        model.closeSeamEditor()
        #expect(model.seamMode == .browsing)

        model.openSeamEditor(revealFirstUncertain: true)
        #expect(model.seamMode == .focused(0))
        model.dragSeam(0, side: .lower, translation: -10, pointsPerPixel: 0.5)
        #expect(model.plan != automatic)
        model.closeSeamEditor()
        #expect(model.plan == automatic)
        #expect(model.draggedSeam == nil)
        #expect(model.seamMode == .browsing)

        model.addRedaction(StitchRedaction(kind: .mosaic, points: [CGPoint(x: 20, y: 20)], radius: 5))
        #expect(!model.canOpenSeamEditor)
        model.openSeamEditor(revealFirstUncertain: true)
        #expect(model.seamMode == .browsing)
        model.undoRedaction()
        model.setCrop(StitchCrop(top: 121))
        #expect(!model.canOpenSeamEditor)
    }

    @Test(arguments: [false, true]) func twoSidedDragReplansLiveAndExportsTheSamePixels(usesDisplayP3: Bool) async throws {
        let model = StitchEditorModel()
        let colorSpace = usesDisplayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        let upper = try rowPattern(seed: 0, colorSpace: colorSpace)
        let lower = try rowPattern(seed: 77, colorSpace: colorSpace)
        var options = StitchOptions()
        options.detectFixedRegions = false
        await model.start(pipeline: pipeline, options: options) { InMemoryImageSource([upper, lower]) }
        let automatic = try #require(model.plan)
        model.openSeamEditor()
        model.focusSeam(0)

        model.dragSeam(0, side: .upper, translation: 12, pointsPerPixel: 0.5)
        model.finishSeamDrag(index: 0, side: .lower)
        #expect(model.draggedSeam == 0)
        #expect(!model.canUndoSeamAdjustment(0))
        #expect(model.plan?.segments.map(\.sourceRect) == [CGRect(x: 0, y: 0, width: 120, height: 96),
                                                           CGRect(x: 0, y: 0, width: 120, height: 120)])
        model.dragSeam(0, side: .upper, translation: 10, pointsPerPixel: 0.5)
        #expect(model.plan?.seams.first?.canvasY == 100)
        #expect(model.plan?.cut(at: 0) == SeamCut(upperEnd: 100, lowerStart: 0))
        model.finishSeamDrag(index: 0, side: .upper)
        let upperOnly = try #require(model.plan)

        model.dragSeam(0, side: .lower, translation: -8, pointsPerPixel: 0.5)
        #expect(model.plan?.seams.first?.canvasY == 100)
        #expect(model.plan?.segments.last?.sourceRect == CGRect(x: 0, y: 16, width: 120, height: 104))
        #expect(model.plan?.cut(at: 0) == SeamCut(upperEnd: 100, lowerStart: 16))
        model.finishSeamDrag(index: 0, side: .lower)
        let edited = try #require(model.plan)
        let renderer = try #require(model.previewRenderer)
        _ = try await renderer.seamImages(0, pixelWidth: Int(edited.canvasSize.width))
        let tile = StitchPreviewTile.make(from: edited, top: 0, pixelWidth: Int(edited.canvasSize.width))
        let renderedPreview = try await renderer.render(tile)
        model.finishSeamFocus()
        model.closeSeamEditor()
        let exported = try #require(await model.prepareShare(format: .png))
        defer { model.removeExportFiles(exported) }
        let previewPNG = exported[0].deletingLastPathComponent().appending(path: "preview.png")
        try ImageFile.write(renderedPreview, to: previewPNG, format: .png)
        #expect(try Data(contentsOf: previewPNG) == Data(contentsOf: exported[0]))
        let exportedImage = try ImageFile.load(exported[0])
        let normalizedExport = try StitchCanvasRegion.render(
            StitchPlan(canvasSize: edited.canvasSize, fixedRegions: .none, segments: [
                StitchSegment(sourceIndex: 0, sourceRect: CGRect(origin: .zero, size: edited.canvasSize), destinationY: 0)
            ], seams: []), width: 120
        ) { _ in exportedImage }
        let previewPixels = try #require(renderedPreview.dataProvider?.data)
        let exportPixels = try #require(normalizedExport.dataProvider?.data)
        #expect(previewPixels as Data == exportPixels as Data)
        #expect(model.canUndoSeamAdjustment(0))

        model.openSeamEditor()
        model.focusSeam(0)
        model.undoSeamAdjustment(0)
        #expect(model.plan == upperOnly)
        model.dragSeam(0, side: .lower, translation: -20, pointsPerPixel: 0.5)
        model.cancelSeamDrag()
        #expect(model.plan == upperOnly)
        model.resetSeam(0)
        #expect(model.plan == automatic)
    }

    @Test func threeImageDragKeepsBothSidesRigidAndExportsTheSameBytesAfterUndoAndReset() async throws {
        let model = StitchEditorModel()
        let images = try [0, 77, 153].map { try rowPattern(seed: $0, colorSpace: CGColorSpace.sRGB, height: 600) }
        var options = StitchOptions()
        options.detectFixedRegions = false
        await model.start(pipeline: StitchPipeline(overlapDetector: HalfOverlap()), options: options) {
            InMemoryImageSource(images)
        }
        func export() async throws -> Data {
            let files = try #require(await model.prepareShare(format: .png))
            defer { model.removeExportFiles(files) }
            return try Data(contentsOf: files[0])
        }
        func focus(_ index: Int = 0) {
            model.openSeamEditor()
            model.focusSeam(index)
        }

        let automatic = try #require(model.plan)
        let automaticPNG = try await export()
        let nextCut = try #require(automatic.cut(at: 1))
        let firstCut = try #require(automatic.cut(at: 0))
        focus()
        let source = try #require(model.focusedSeamSource)
        let renderer = try #require(model.previewRenderer)
        let bands = SeamPreviewBands(sourcePlan: source, index: 0, viewportRows: 400)
        let preview = try await renderer.seamBands(bands, plan: source, pixelWidth: 120, statusBar: nil)

        func verifyPreview(_ plan: StitchPlan) async throws -> SeamFocusGeometry {
            let cut = try #require(plan.cut(at: 0))
            let seamY = plan.seams[0].canvasY
            let sourceY = source.seams[0].canvasY
            let geometry = SeamFocusGeometry(viewportHeight: 800, scale: 1, seamY: seamY,
                                             sourceSeamY: sourceY, cropTop: 0, lowerStart: cut.lowerStart)
            let upperRows = min(400, seamY)
            let lowerRows = min(400, Int(plan.canvasSize.height) - seamY)
            let upperY = bands.upper.count - Int(geometry.upperShift) - upperRows
            let lowerY = -Int(geometry.lowerShift)
            let tile = StitchPreviewTile(id: seamY - upperRows,
                                         plan: StitchPlanRegion.rows((seamY - upperRows)..<(seamY + lowerRows), of: plan),
                                         pixelWidth: 120)
            let compact = try await renderer.render(tile)
            for (band, bandY, compactY, count) in [(preview.upper, upperY, 0, upperRows),
                                                   (preview.lower, lowerY, upperRows, lowerRows)] {
                let bandData = try #require(band.dataProvider?.data) as Data
                let compactData = try #require(compact.dataProvider?.data) as Data
                let equalRows = (0..<count).allSatisfy { row in
                    let a = (bandY + row) * band.bytesPerRow
                    let b = (compactY + row) * compact.bytesPerRow
                    return bandData[a..<(a + 480)] == compactData[b..<(b + 480)]
                }
                #expect(equalRows)
            }
            return geometry
        }

        let originalGeometry = try await verifyPreview(automatic)
        model.dragSeam(0, side: .upper, translation: 100, pointsPerPixel: 1)
        let upperOnly = try #require(model.plan)
        let upperGeometry = try await verifyPreview(upperOnly)
        #expect(upperOnly.cut(at: 0)?.upperEnd == firstCut.upperEnd - 100)
        #expect(upperGeometry.upperShift - originalGeometry.upperShift == 100)
        #expect(upperGeometry.lowerShift == originalGeometry.lowerShift)
        #expect(upperGeometry.lineY == originalGeometry.lineY)
        #expect(upperOnly.cut(at: 1) == nextCut)
        model.finishSeamDrag(index: 0, side: .upper)
        model.closeSeamEditor()
        let upperPNG = try await export()

        focus()
        model.dragSeam(0, side: .lower, translation: -10_000, pointsPerPixel: 1)
        let pushed = try #require(model.plan)
        let pushedGeometry = try await verifyPreview(pushed)
        #expect(pushedGeometry.upperShift == upperGeometry.upperShift)
        #expect(pushedGeometry.lowerShift == -CGFloat(nextCut.upperEnd - 44))
        #expect(pushed.seams[1].canvasY - pushed.seams[0].canvasY == 44)
        #expect(pushed.cut(at: 1) == nextCut)
        #expect(pushed.segments.filter { $0.sourceIndex == 2 }.map(\.sourceRect)
                == automatic.segments.filter { $0.sourceIndex == 2 }.map(\.sourceRect))

        model.dragSeam(0, side: .lower, translation: 10_000, pointsPerPixel: 1)
        let pulled = try #require(model.plan)
        let pulledGeometry = try await verifyPreview(pulled)
        #expect(pulled.cut(at: 0)?.lowerStart == 0)
        #expect(pulledGeometry.lowerShift == 0)
        #expect(pulled.cut(at: 1) == nextCut)
        #expect(pulled.seams[1].canvasY - pushed.seams[1].canvasY == nextCut.upperEnd - 44)
        model.finishSeamDrag(index: 0, side: .lower)
        model.undoSeamAdjustment(0)
        #expect(model.plan == upperOnly)
        model.closeSeamEditor()
        #expect(try await export() == upperPNG)

        focus(1)
        model.dragSeam(1, side: .upper, translation: 10_000, pointsPerPixel: 1)
        #expect(model.plan?.cut(at: 0) == upperOnly.cut(at: 0))
        #expect(model.plan?.cut(at: 1)?.upperEnd == firstCut.lowerStart + 44)
        model.cancelSeamDrag()
        model.finishSeamFocus()
        model.focusSeam(0)
        model.resetSeam(0)
        #expect(model.plan == automatic)
        model.closeSeamEditor()
        #expect(try await export() == automaticPNG)
    }

    @Test func twoSidedDragKeepsTheActiveSeamInsideTheCroppedCanvas() async throws {
        let model = StitchEditorModel()
        let image = try sampleImage()
        var options = StitchOptions()
        options.detectFixedRegions = false
        await model.start(pipeline: pipeline, options: options) { InMemoryImageSource([image, image]) }
        let crop = StitchCrop(top: 94)
        model.setCrop(crop)
        model.openSeamEditor()
        model.focusSeam(0)

        model.dragSeam(0, side: .upper, translation: 10, pointsPerPixel: 0.5)
        #expect(model.plan?.seams.first?.canvasY == 6)
        model.dragSeam(0, side: .upper, translation: 20, pointsPerPixel: 0.5)
        #expect(model.draggedSeam == 0)
        #expect(model.plan?.seams.first?.canvasY == 1)
        model.finishSeamDrag(index: 0, side: .upper)
        #expect(model.crop == crop)

        model.undoSeamAdjustment(0)
        #expect(model.plan?.seams.first?.canvasY == 26)
        #expect(model.crop == crop)
    }

    @Test func sliceExportWorksEvenWhenSingleImageExceedsItsLimit() async throws {
        let model = StitchEditorModel()
        let image = try sampleImage()
        var options = StitchOptions()
        options.detectFixedRegions = false
        options.maximumOutputPixels = 10_000
        await model.start(pipeline: pipeline, options: options) {
            InMemoryImageSource([image, image])
        }

        #expect(await model.prepareShare(format: .png) == nil)
        #expect(model.notice?.contains("切片导出") == true)
        #expect(model.phase == .editing)
        let urls = try #require(await model.prepareShare(format: .png, sliceHeight: 100))
        let heights = try urls.map { try ImageFile.load($0).height }
        #expect(heights == [80, 80, 80])
        #expect(heights.reduce(0, +) == 240)
        #expect(urls.map(\.lastPathComponent) == ["长图-001.png", "长图-002.png", "长图-003.png"])
        #expect(model.phase == .editing)
    }

    @Test func sliceRebasesSegmentsAcrossASeam() throws {
        let analysis = StitchAnalysis(
            imageSizes: Array(repeating: CGSize(width: 120, height: 120), count: 2),
            fixedRegions: FixedRegions(top: 10, bottom: 10),
            overlaps: [OverlapResult(offset: 60, confidence: 1)]
        )
        let plan = try StitchPlanner.makePlan(analysis)
        let region = StitchCanvasRegion.plan(plan, rows: 80..<120)
        #expect(region.canvasSize.height == 40)
        #expect(region.segments.map(\.sourceIndex) == [0, 1])
        #expect(region.segments.map(\.destinationY) == [0, 10])
        #expect(region.segments.map(\.sourceRect.minY) == [80, 30])
        #expect(region.segments.map(\.sourceRect.height) == [10, 30])
    }

    @Test func failedLoadShowsRecoveryAndCannotExport() async {
        let model = StitchEditorModel()
        await model.start(pipeline: pipeline, options: StitchOptions()) {
            throw AppError.photoImportFailed
        }
        #expect(model.phase == .failed(StitchEditorModel.describe(AppError.photoImportFailed)))
        #expect(await model.prepareShare(format: .png) == nil)
    }

    @Test func savesBeforeAskingToDeleteAndKeepsPhotosOnCancellation() async throws {
        let image = try sampleImage()
        let photos = MockPhotos(image: image)
        let model = StitchEditorModel(items: [], photos: photos)
        var options = StitchOptions()
        options.detectFixedRegions = false
        await model.start(pipeline: pipeline, options: options)

        photos.failSave = true
        await model.save(format: .png, deleteOriginals: true, photos: photos)
        #expect(photos.calls == ["save"])
        #expect(model.phase == .editing)
        #expect(model.notice?.contains("未能存入相册") == true)

        photos.failSave = false
        await model.save(format: .png, deleteOriginals: true, photos: photos)
        #expect(photos.calls == ["save", "save", "delete"])
        #expect(photos.savedHeight == 240)
        #expect(model.phase == .editing)
        #expect(model.notice == "已保存，原图已保留")
    }

    @Test func framedSinglePhotoNeverRequestsDeletion() async throws {
        let photos = MockPhotos(image: try sampleImage())
        let model = StitchEditorModel(screenshotIDs: ["single"], photos: photos)
        await model.start(pipeline: pipeline, options: StitchOptions())
        model.setScreenshotFrame(.phone)
        await model.save(format: .png, deleteOriginals: true, photos: photos)
        #expect(photos.calls == ["save"])
        #expect(photos.savedHeight == 134)
    }

    private var pipeline: StitchPipeline { StitchPipeline(overlapDetector: NoOverlap()) }

    private func sampleImage() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 120, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
        return try #require(context.makeImage())
    }

    private func rowPattern(seed: Int, colorSpace: CFString, height: Int = 120) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 120, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: colorSpace)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for row in 0..<height {
            context.setFillColor(red: CGFloat((row * 19 + seed) % 255) / 255, green: 0.5, blue: 0.25, alpha: 1)
            context.fill(CGRect(x: 0, y: row, width: 120, height: 1))
        }
        return try #require(context.makeImage())
    }
}

private actor ImportProbe {
    private(set) var active = 0
    private(set) var peak = 0

    func enter() {
        active += 1
        peak = max(peak, active)
    }

    func leave() { active -= 1 }
}

private struct NoOverlap: OverlapDetecting {
    func detectOverlap(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, minimumOverlap: Int) throws -> OverlapResult {
        OverlapResult(offset: upper.height - fixed.top - fixed.bottom, confidence: 0)
    }
}

private struct HalfOverlap: OverlapDetecting {
    func detectOverlap(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, minimumOverlap: Int) throws -> OverlapResult {
        OverlapResult(offset: upper.height / 2, confidence: 1)
    }
}

@MainActor
private final class MockPhotos: StitchPhotoLibrary {
    let image: CGImage
    var calls: [String] = []
    var failSave = false
    var savedHeight: Int?

    init(image: CGImage) { self.image = image }

    func exportPickedItems(_ items: [PhotosPickerItem], to directory: URL) async throws -> [PickedImage] {
        try (0..<2).map { index in
            let url = directory.appending(path: "\(index).png")
            try ImageFile.write(image, to: url, format: .png)
            return PickedImage(fileURL: url, assetIdentifier: String(index))
        }
    }

    func exportScreenshots(_ ids: [String], to directory: URL) async throws -> [PickedImage] {
        try ids.enumerated().map { index, id in
            let file = directory.appending(path: "recent-\(index).png")
            try ImageFile.write(image, to: file, format: .png)
            return PickedImage(fileURL: file, assetIdentifier: id)
        }
    }

    func saveToPhotos(fileURL: URL) async throws {
        calls.append("save")
        if failSave { throw AppError.photoAddDenied }
        savedHeight = try ImageFile.load(fileURL).height
    }

    func deleteAssets(identifiers: [String]) async throws -> Bool {
        #expect(identifiers == ["0", "1"])
        calls.append("delete")
        return false
    }
}
