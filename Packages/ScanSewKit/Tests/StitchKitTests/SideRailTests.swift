import CoreGraphics
import Foundation
import SharedKit
import Testing
@testable import StitchKit

/// Duo 侧栏：固定竖向侧栏的检测、只在内容列里找重叠、三种侧栏模式的渲染。
@Suite("固定侧栏（合成）")
struct SideRailSyntheticTests {
    static let threshold = StitchOptions().lowConfidenceThreshold

    func analyze(_ images: [CGImage], options: StitchOptions = StitchOptions()) async throws -> StitchAnalysis {
        try await StitchPipeline().analyze(InMemoryImageSource(images), options: options)
    }

    func expectExact(_ fixture: SyntheticRailScreenshots, _ analysis: StitchAnalysis, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(analysis.fixedRegions == fixture.base.fixed, sourceLocation: sourceLocation)
        #expect(analysis.overlaps.map(\.offset) == fixture.base.offsets, sourceLocation: sourceLocation)
        for seam in analysis.overlaps {
            #expect(seam.confidence >= Self.threshold, "拼缝标橙：\(seam)", sourceLocation: sourceLocation)
        }
    }

    @Test("深色右侧栏（时间跳变 + 导航胶囊）：检出右栏、偏移全对、不标橙，分界落在状态区与胶囊之间的空隙")
    func darkRightRail() async throws {
        let fixture = SyntheticRailScreenshots.make(side: .right, dark: true)
        let analysis = try await analyze(fixture.screenshots)
        let rail = try #require(analysis.sideRails.right)
        #expect(analysis.sideRails.left == nil)
        // 内容最右边 8 px 本来就是静止的空白边距，也算进侧栏
        #expect((70...78).contains(rail.width), "侧栏宽 \(rail.width)")
        #expect(fixture.gap.contains(rail.splitY), "分界 \(rail.splitY) 不在空隙 \(fixture.gap) 内")
        #expect(rail.fillRow == rail.splitY)
        expectExact(fixture, analysis)
    }

    @Test("浅色右侧栏：同样检出、偏移全对")
    func lightRightRail() async throws {
        let fixture = SyntheticRailScreenshots.make(side: .right, dark: false, timeChangesAt: 1)
        let analysis = try await analyze(fixture.screenshots)
        let rail = try #require(analysis.sideRails.right)
        #expect((70...78).contains(rail.width))
        #expect(fixture.gap.contains(rail.splitY))
        expectExact(fixture, analysis)
    }

    @Test("左侧边栏（分栏 App）：检出左栏，右侧为空")
    func leftRail() async throws {
        let fixture = SyntheticRailScreenshots.make(side: .left, dark: false, railWidth: 96)
        let analysis = try await analyze(fixture.screenshots)
        let rail = try #require(analysis.sideRails.left)
        #expect(analysis.sideRails.right == nil)
        #expect((96...104).contains(rail.width), "侧栏宽 \(rail.width)")
        #expect(fixture.gap.contains(rail.splitY))
        expectExact(fixture, analysis)
    }

    @Test("侧栏排满图标没有空隙：分界退到 0（整条侧栏取最后一张），不腰斩图标")
    func noGapFallsBackToWholeLastRail() async throws {
        let fixture = SyntheticRailScreenshots.make(evenIcons: true)
        let analysis = try await analyze(fixture.screenshots)
        let rail = try #require(analysis.sideRails.right)
        #expect(rail.splitY == 0)
        expectExact(fixture, analysis)
    }

    @Test("普通竖屏截图（各种既有合成样例）：两侧都没有侧栏")
    func plainScreenshotsHaveNoRails() async throws {
        let variants: [SyntheticScreenshots] = [
            .make(),
            .make(fixed: .none),
            .make(blankRowsEvery: 120),
            .make(floatingBarRows: 40),
            .make(floatingHeaderRows: 30, screenGradient: 0.2),
            .make(screenGradient: 0.25),
            .make(periodic: (range: 0..<1600, period: 150)),
            .make(firstHeaderDiffers: true, translucentHeaderRows: 20),
            .make(width: 1179, screenHeight: 2556, fixed: FixedRegions(top: 290, bottom: 250),
                  contentStarts: [0, 1300, 2600]),
        ]
        for (index, fixture) in variants.enumerated() {
            let planes = try fixture.screenshots.map { try LumaPlane($0) }
            #expect(SideRailDetector().detect(in: planes) == .none, "第 \(index) 组误检出侧栏")
        }
    }

    @Test("关闭侧栏检测时与原来完全相同")
    func detectionCanBeTurnedOff() async throws {
        let fixture = SyntheticRailScreenshots.make()
        var options = StitchOptions()
        options.detectSideRails = false
        let analysis = try await analyze(fixture.screenshots, options: options)
        #expect(analysis.sideRails == .none)
    }
}

@Suite("固定侧栏：三种模式的拼接方案与渲染")
struct SideRailRenderTests {
    static let split = 260

    func render(_ plan: StitchPlan, _ images: [CGImage]) throws -> CGImage {
        try CoreGraphicsStitchRenderer().render(plan, source: InMemoryImageSource(images))
    }

    func crop(_ image: CGImage, x: Int, y: Int, width: Int, height: Int) throws -> CGImage {
        try #require(image.cropping(to: CGRect(x: x, y: y, width: width, height: height)))
    }

    func plan(_ fixture: SyntheticRailScreenshots, _ mode: SideRailMode, cuts: [Int: SeamCut] = [:]) throws -> StitchPlan {
        try StitchPlanner.makePlan(fixture.analysis(splitY: Self.split), cuts: cuts, railMode: mode)
    }

    @Test("裁去侧栏：输出等于纯内容长图（宽度 = 内容列宽）", arguments: [SyntheticRailScreenshots.Side.left, .right])
    func cropRailEqualsContent(side: SyntheticRailScreenshots.Side) throws {
        let fixture = SyntheticRailScreenshots.make(side: side)
        let plan = try plan(fixture, .cropRail)
        #expect(Int(plan.canvasSize.width) == fixture.base.screenshots[0].width)
        #expect(plan.railPatches.isEmpty)
        #expect(plan.segments.allSatisfy { Int($0.sourceRect.minX) == fixture.contentX })
        #expect(PixelCompare.firstDifference(try render(plan, fixture.screenshots), fixture.base.expected) == nil)
    }

    @Test("原样：宽度不变，内容列等于纯内容长图，侧栏随每段重复", arguments: [SyntheticRailScreenshots.Side.left, .right])
    func keepOriginal(side: SyntheticRailScreenshots.Side) throws {
        let fixture = SyntheticRailScreenshots.make(side: side)
        let plan = try plan(fixture, .keepOriginal)
        let rails = try StitchPlanner.makePlan(fixture.base.analysis)
        #expect(plan.segments.map(\.sourceRect.minY) == rails.segments.map(\.sourceRect.minY))
        #expect(plan.railPatches.isEmpty)
        let image = try render(plan, fixture.screenshots)
        #expect(image.width == fixture.width)
        let content = try crop(image, x: fixture.contentX, y: 0, width: fixture.base.expected.width, height: image.height)
        #expect(PixelCompare.firstDifference(content, fixture.base.expected) == nil)
    }

    @Test("单份侧栏：内容不变；侧栏上段取第一张、下段取最后一张、中间整齐贯通", arguments: [SyntheticRailScreenshots.Side.left, .right])
    func singleChrome(side: SyntheticRailScreenshots.Side) throws {
        let fixture = SyntheticRailScreenshots.make(side: side)
        let keep = try plan(fixture, .keepOriginal)
        let plan = try plan(fixture, .singleChrome)
        #expect(plan.segments == keep.segments)
        #expect(plan.seams == keep.seams)
        #expect(plan.canvasSize == keep.canvasSize)
        let image = try render(plan, fixture.screenshots)
        let height = image.height, screen = fixture.screenshots[0].height, w = fixture.railWidth
        let content = try crop(image, x: fixture.contentX, y: 0, width: fixture.base.expected.width, height: height)
        #expect(PixelCompare.firstDifference(content, fixture.base.expected) == nil)

        let first = try #require(fixture.screenshots.first), last = try #require(fixture.screenshots.last)
        let top = try crop(image, x: fixture.railX, y: 0, width: w, height: Self.split)
        #expect(PixelCompare.firstDifference(top, try crop(first, x: fixture.railX, y: 0, width: w, height: Self.split)) == nil)
        let bottomHeight = screen - Self.split
        let bottom = try crop(image, x: fixture.railX, y: height - bottomHeight, width: w, height: bottomHeight)
        #expect(PixelCompare.firstDifference(bottom, try crop(last, x: fixture.railX, y: Self.split, width: w, height: bottomHeight)) == nil)
        // 中间每一行都等于最后一张第 split 行（时间只出现一次，不再有 22:31 下面冒出 22:32）
        let row = try crop(last, x: fixture.railX, y: Self.split, width: w, height: 1)
        for y in stride(from: Self.split, to: height - bottomHeight, by: 37) {
            #expect(PixelCompare.firstDifference(try crop(image, x: fixture.railX, y: y, width: w, height: 1), row) == nil, "第 \(y) 行")
        }
    }

    @Test("超长图渲染器与内存渲染器三种模式逐像素一致", arguments: SideRailMode.allCases)
    func mappedRendererMatches(mode: SideRailMode) throws {
        for side in [SyntheticRailScreenshots.Side.left, .right] {
            let fixture = SyntheticRailScreenshots.make(side: side)
            let plan = try plan(fixture, mode)
            let url = FileManager.default.temporaryDirectory.appending(path: "scansew-rail-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: url) }
            try MappedFileStitchRenderer().render(plan, source: InMemoryImageSource(fixture.screenshots), to: url, format: .png)
            #expect(PixelCompare.firstDifference(try ImageFile.load(url), try render(plan, fixture.screenshots)) == nil, "\(mode) \(side)")
        }
    }

    @Test("贯通段超过一块（> 1024 行）时两个渲染器仍一致")
    func longFillMatches() throws {
        let base = SyntheticScreenshots.make(contentStarts: [0, 300, 600, 900, 1200, 1500, 1800, 2100])
        let fixture = SyntheticRailScreenshots.make(base: base)
        let plan = try plan(fixture, .singleChrome)
        let fill = try #require(plan.railPatches.first { $0.kind == .repeatRow })
        #expect(fill.height > StitchCompositor.repeatChunk)
        let url = FileManager.default.temporaryDirectory.appending(path: "scansew-rail-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try MappedFileStitchRenderer().render(plan, source: InMemoryImageSource(fixture.screenshots), to: url, format: .png)
        #expect(PixelCompare.firstDifference(try ImageFile.load(url), try render(plan, fixture.screenshots)) == nil)
    }

    @Test("裁剪首尾、取画布一段：侧栏贴片随行裁切，渲染等于整图的对应行", arguments: SideRailMode.allCases)
    func cropAndRegionsStayAligned(mode: SideRailMode) throws {
        let fixture = SyntheticRailScreenshots.make()
        let plan = try plan(fixture, mode)
        let full = try render(plan, fixture.screenshots)
        let cropped = StitchCrop(top: 230, bottom: 410).apply(to: plan)
        #expect(PixelCompare.firstDifference(
            try render(cropped, fixture.screenshots),
            try crop(full, x: 0, y: 230, width: full.width, height: full.height - 640)
        ) == nil)
        for rows in [0..<17, 250..<275, 700..<1300, (full.height - 300)..<full.height] {
            let region = StitchPlanRegion.rows(rows, of: plan)
            #expect(PixelCompare.firstDifference(
                try render(region, fixture.screenshots), try crop(full, x: 0, y: rows.lowerBound, width: full.width, height: rows.count)
            ) == nil, "\(mode) \(rows)")
        }
        // 智能切片拼回去等于整图
        let slices = try ImageSlicer.smartPlans(plan, source: InMemoryImageSource(fixture.screenshots), maxSliceHeight: 500)
        var y = 0
        for slice in slices {
            let image = try render(slice, fixture.screenshots)
            #expect(PixelCompare.firstDifference(image, try crop(full, x: 0, y: y, width: full.width, height: image.height)) == nil)
            y += image.height
        }
        #expect(y == full.height)
    }

    @Test("手动切换行让长图比一屏还短：贴片不越界、不倒置，渲染不出错", arguments: SideRailMode.allCases)
    func shortCanvasIsSafe(mode: SideRailMode) throws {
        let fixture = SyntheticRailScreenshots.make(base: .make(contentStarts: [0, 300]))
        let plan = try plan(fixture, mode, cuts: [0: SeamCut(upperEnd: 100, lowerStart: 400)])
        let height = Int(plan.canvasSize.height)
        #expect(height < fixture.screenshots[0].height)
        for patch in plan.railPatches {
            #expect(patch.height > 0 && patch.destinationY >= 0 && patch.destinationY + patch.height <= height)
        }
        _ = try render(plan, fixture.screenshots)
    }

    @Test("拼缝手动调整（双侧切换行）在三种模式下行位置相同", arguments: SideRailMode.allCases)
    func manualCutsKeepRows(mode: SideRailMode) throws {
        let fixture = SyntheticRailScreenshots.make()
        let cuts = [1: SeamCut(upperEnd: 400, lowerStart: 180)]
        let keep = try plan(fixture, .keepOriginal, cuts: cuts)
        let other = try plan(fixture, mode, cuts: cuts)
        #expect(other.seams == keep.seams)
        #expect(other.canvasSize.height == keep.canvasSize.height)
        #expect(other.segments.map(\.sourceRect.minY) == keep.segments.map(\.sourceRect.minY))
        #expect(other.cut(at: 1) == SeamCut(upperEnd: 400, lowerStart: 180))
    }

    @Test("打码 / 状态栏图块在裁去侧栏的窄画布上不越界")
    func redactionOnCroppedCanvas() throws {
        let fixture = SyntheticRailScreenshots.make()
        let plan = try plan(fixture, .cropRail)
        let strokes = [
            StitchRedaction(kind: .mosaic, points: [CGPoint(x: 290, y: 100), CGPoint(x: 360, y: 140)], radius: 20),
            StitchRedaction(kind: .blur, points: [CGPoint(x: -30, y: 900)], radius: 40),
        ]
        let redacted = StitchRedactedSource(plan: plan, source: InMemoryImageSource(fixture.screenshots), redactions: strokes)
        let image = try render(redacted.plan, (0..<redacted.count).map { try redacted.image(at: $0) })
        #expect(image.width == Int(plan.canvasSize.width))
        #expect(image.height == Int(plan.canvasSize.height))
    }

    @Test("没有侧栏时三种模式与原来完全相同", arguments: SideRailMode.allCases)
    func noRailsIgnoresMode(mode: SideRailMode) throws {
        let fixture = SyntheticScreenshots.make()
        let plan = try StitchPlanner.makePlan(fixture.analysis, railMode: mode)
        #expect(plan == (try StitchPlanner.makePlan(fixture.analysis)))
        #expect(plan.railPatches.isEmpty)
    }

    @Test("旧 JSON（没有侧栏字段）照常解码；新字段往返不变")
    func codableCompatibility() throws {
        let fixture = SyntheticRailScreenshots.make()
        let old = try JSONEncoder().encode(fixture.base.analysis)
        let decoded = try JSONDecoder().decode(StitchAnalysis.self, from: old)
        #expect(decoded.sideRails == .none)
        let withRails = fixture.analysis(splitY: Self.split)
        #expect(try JSONDecoder().decode(StitchAnalysis.self, from: JSONEncoder().encode(withRails)) == withRails)

        let plan = try plan(fixture, .singleChrome)
        #expect(try JSONDecoder().decode(StitchPlan.self, from: JSONEncoder().encode(plan)) == plan)
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plan)) as? [String: Any])
        legacy["railPatches"] = nil
        let legacyPlan = try JSONDecoder().decode(StitchPlan.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(legacyPlan.railPatches.isEmpty)

        var options = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(StitchOptions())) as? [String: Any])
        options["detectSideRails"] = nil
        options["sideRailMode"] = nil
        let decodedOptions = try JSONDecoder().decode(StitchOptions.self, from: JSONSerialization.data(withJSONObject: options))
        #expect(decodedOptions == StitchOptions())
    }
}

/// 单份侧栏的贯通段从长图顶部一直铺到底部：超长图渲染器要分块画、边画边释放，内存上限与普通超长图相同。
/// 与 `MappedFileRendererTests/memoryPeak` 一样默认跳过，scripts/test.sh 单独进程运行：
///   SCANSEW_MEMORY_TEST=1 swift test --package-path Packages/ScanSewKit --filter SideRailMemoryTests
@Suite("超长图渲染：单份侧栏内存")
struct SideRailMemoryTests {
    @Test("100 张 1179×2556 截图 + 右侧 18% 侧栏，单份侧栏导出 PNG：内存峰值增量 < 300 MB",
          .enabled(if: ProcessInfo.processInfo.environment["SCANSEW_MEMORY_TEST"] == "1"))
    func singleChromeMemoryPeak() throws {
        let analysis = StitchAnalysis(
            imageSizes: Array(repeating: CGSize(width: 1179, height: 2556), count: 100),
            fixedRegions: FixedRegions(top: 290, bottom: 250),
            overlaps: Array(repeating: OverlapResult(offset: 1500, confidence: 1), count: 99),
            sideRails: FixedSideRails(right: SideRail(width: 212, splitY: 1200, fillRow: 1200))
        )
        let plan = try StitchPlanner.makePlan(analysis, railMode: .singleChrome)
        #expect(plan.railPatches.contains { $0.kind == .repeatRow && $0.height > 100_000 })
        let url = FileManager.default.temporaryDirectory.appending(path: "scansew-rail-memory-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let monitor = FootprintMonitor()
        monitor.start()
        try MappedFileStitchRenderer().render(plan, source: LazyScreenshotSource(count: 100, width: 1179, height: 2556), to: url, format: .png)
        let megabytes = Double(monitor.stop()) / 1_048_576
        print("[memory] 单份侧栏 画布 \(Int(plan.canvasSize.width))×\(Int(plan.canvasSize.height))，峰值增量 \(String(format: "%.0f", megabytes)) MB")
        #expect(megabytes < 300)
    }
}
