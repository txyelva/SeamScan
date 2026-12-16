import ScanSewAppCore
import CoreGraphics
import Foundation
import SharedKit
import StitchKit
import Testing
@testable import ScanSew

/// Duo 侧栏：编辑页只在检测到固定侧栏时提供「侧栏」切换；切换后预览、导出逐像素一致。
@MainActor
struct StitchSideRailTests {
    static let contentWidth = 240
    static let railWidth = 60
    static let screenHeight = 600
    static let starts = [0, 300, 600]

    @Test func plainScreenshotsHideTheSideRailSwitch() async throws {
        let model = StitchEditorModel()
        let shots = try Self.screenshots(rail: nil)
        await model.start(pipeline: StitchPipeline(), options: StitchOptions()) { InMemoryImageSource(shots) }
        #expect(model.phase == .editing)
        #expect(!model.hasSideRails)
        let plan = try #require(model.plan)
        #expect(plan.railPatches.isEmpty)
        model.setRailMode(.cropRail)
        #expect(model.plan == plan)
    }

    @Test(arguments: [false, true]) func switchingModesKeepsSeamsAndCrop(leftRail: Bool) async throws {
        let model = StitchEditorModel()
        let shots = try Self.screenshots(rail: leftRail ? .left : .right)
        await model.start(pipeline: StitchPipeline(), options: StitchOptions()) { InMemoryImageSource(shots) }
        #expect(model.phase == .editing)
        #expect(model.hasSideRails)
        #expect(model.railMode == .singleChrome)
        #expect(leftRail ? model.sideRails.left != nil : model.sideRails.right != nil)
        #expect(model.lowConfidenceCount == 0)
        let fullWidth = Self.contentWidth + Self.railWidth
        #expect(model.plan?.seams.map(\.overlap.offset) == [300, 300])
        model.setCrop(StitchCrop(top: 20, bottom: 30))
        let single = try #require(model.plan)
        #expect(Int(single.canvasSize.width) == fullWidth)
        #expect(!single.railPatches.isEmpty)

        model.setRailMode(.cropRail)
        let cropped = try #require(model.plan)
        #expect(Int(cropped.canvasSize.width) <= Self.contentWidth)
        #expect(Int(cropped.canvasSize.width) >= Self.contentWidth - 8)
        #expect(cropped.railPatches.isEmpty)
        #expect(cropped.seams == single.seams)
        #expect(cropped.canvasSize.height == single.canvasSize.height)
        #expect(model.crop == StitchCrop(top: 20, bottom: 30))

        model.setRailMode(.keepOriginal)
        let original = try #require(model.plan)
        #expect(Int(original.canvasSize.width) == fullWidth)
        #expect(original.railPatches.isEmpty)
        #expect(original.segments == single.segments)

        model.setRailMode(.singleChrome)
        #expect(model.plan == single)
    }

    @Test func redactionsFollowContentWhenTheLeftRailIsCropped() async throws {
        let model = StitchEditorModel()
        let shots = try Self.screenshots(rail: .left)
        await model.start(pipeline: StitchPipeline(), options: StitchOptions()) { InMemoryImageSource(shots) }
        let left = model.sideRails.leftWidth
        #expect(left > 0)
        model.addRedaction(StitchRedaction(kind: .mosaic, points: [CGPoint(x: 150, y: 400)], radius: 12))
        model.setRailMode(.cropRail)
        #expect(model.redactions.first?.points == [CGPoint(x: 150 - CGFloat(left), y: 400)])
        let exported = try #require(await model.prepareShare(format: .png))
        model.removeExportFiles(exported)
        model.setRailMode(.singleChrome)
        #expect(model.redactions.first?.points == [CGPoint(x: 150, y: 400)])
    }

    /// 预览图块（原尺寸）与导出的 PNG 逐像素一致，三种模式都是。画布超过一个图块（768 行）。
    @Test(arguments: SideRailMode.allCases) func previewMatchesExport(mode: SideRailMode) async throws {
        let model = StitchEditorModel()
        let shots = try Self.screenshots(rail: .right)
        await model.start(pipeline: StitchPipeline(), options: StitchOptions()) { InMemoryImageSource(shots) }
        model.setRailMode(mode)
        let plan = try #require(model.plan)
        let renderer = try #require(model.previewRenderer)
        let width = Int(plan.canvasSize.width)
        let tiles = StitchPreviewTile.make(from: plan, pixelWidth: width)
        #expect(tiles.count == 2)

        let exported = try #require(await model.prepareShare(format: .png))
        defer { model.removeExportFiles(exported) }
        let exportPixels = try Self.rgba(ImageFile.load(exported[0]))
        #expect(exportPixels.width == width)
        var preview: [UInt8] = []
        for tile in tiles {
            preview += try Self.rgba(await renderer.render(tile)).bytes
        }
        #expect(preview == exportPixels.bytes)
    }

    // MARK: 样本

    enum Side { case left, right }

    /// 三屏 300×600：内容 240 宽、每屏向下滚 300 行；`rail` 不为 nil 时一侧加 60 宽的固定侧栏
    /// （上段状态、空隙、下段 5 图标导航胶囊，第 3 张的时间变了一位）。
    static func screenshots(rail: Side?) throws -> [CGImage] {
        let pageHeight = starts.last! + screenHeight
        let page = try draw(width: contentWidth, height: pageHeight) { context, fill in
            fill(1, CGRect(x: 0, y: 0, width: contentWidth, height: pageHeight))
            var seed: UInt64 = 7
            func next() -> Int {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Int((seed >> 33) % 1000)
            }
            var y = 0
            while y < pageHeight {
                let line = 10 + next() % 14
                var x = 6
                while x < contentWidth - 6 {
                    let w = 8 + next() % 40
                    context.setFillColor(red: CGFloat(next()) / 1000, green: CGFloat(next()) / 1000, blue: CGFloat(next()) / 1000, alpha: 1)
                    context.fill(CGRect(x: x, y: pageHeight - y - line + 3, width: min(w, contentWidth - 6 - x), height: line - 3))
                    x += w + 3 + next() % 6
                }
                y += line
            }
        }
        return try starts.enumerated().map { index, start in
            let width = contentWidth + (rail == nil ? 0 : railWidth)
            let contentX = rail == .left ? railWidth : 0
            return try draw(width: width, height: screenHeight) { context, fill in
                let slice = page.cropping(to: CGRect(x: 0, y: start, width: contentWidth, height: screenHeight))!
                context.draw(slice, in: CGRect(x: contentX, y: 0, width: contentWidth, height: screenHeight))
                guard let rail else { return }
                let x = rail == .left ? 0 : contentWidth
                let w = railWidth
                fill(0.1, CGRect(x: x, y: 0, width: w, height: screenHeight))
                fill(0, CGRect(x: x + 12, y: 20, width: w - 24, height: 90))
                fill(0.9, CGRect(x: x + 20, y: 50, width: w - 40, height: 16))
                for digit in 0..<3 {
                    fill(0.9, CGRect(x: x + 6 + digit * 17, y: 125, width: 12, height: index == 2 && digit == 2 ? 10 : 18))
                }
                fill(0.25, CGRect(x: x + 4, y: 330, width: w - 8, height: 250))
                for icon in 0..<5 {
                    fill(0.9, CGRect(x: x + w / 2 - 10, y: 345 + icon * 46, width: 20, height: 20))
                }
            }
        }
    }

    /// y 轴向下的绘制：`fill(gray, rect)`
    static func draw(width: Int, height: Int, _ body: (CGContext, (CGFloat, CGRect) -> Void) -> Void) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setShouldAntialias(false)
        body(context) { gray, rect in
            context.setFillColor(gray: gray, alpha: 1)
            context.fill(CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
        }
        return try #require(context.makeImage())
    }

    static func rgba(_ image: CGImage) throws -> (width: Int, bytes: [UInt8]) {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        try #require(ok)
        return (image.width, bytes)
    }
}
