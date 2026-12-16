import CoreGraphics
import Testing
@testable import StitchKit

// 下面的测试是 M1 的验收标准。实现对应任务卡后，删掉 `.disabled(...)` 让它们跑起来。

@Suite("固定区域检测（M1-1）")
struct FixedRegionDetectorTests {
    let detector = RowSignatureFixedRegionDetector()

    @Test("找出模拟截图的顶栏与底栏（误差 ≤ 2 像素）")
    func detectsHeaderAndFooter() throws {
        let fixture = SyntheticScreenshots.make()
        let result = try detector.detect(in: fixture.screenshots)
        #expect(abs(result.top - fixture.fixed.top) <= 2)
        #expect(abs(result.bottom - fixture.fixed.bottom) <= 2)
    }

    @Test("没有固定栏时返回 0")
    func noFixedRegions() throws {
        let fixture = SyntheticScreenshots.make(fixed: .none)
        let result = try detector.detect(in: fixture.screenshots)
        #expect(result == .none)
    }

    @Test("每屏开头都是空白行：顶栏可能多算几行，但拼出的长图仍然正确")
    func blankRowsAtScrollStart() throws {
        let starts = [0, 300, 550, 950, 1070]
        let fixture = SyntheticScreenshots.make(contentStarts: starts, blankRanges: starts.map { $0..<($0 + 25) })
        let result = try detector.detect(in: fixture.screenshots)
        #expect(result.top >= 58 && result.top <= 60 + 25)
        #expect(abs(result.bottom - fixture.fixed.bottom) <= 2)

        var analysis = fixture.analysis
        analysis.fixedRegions = result
        let plan = try StitchPlanner.makePlan(analysis)
        let output = try CoreGraphicsStitchRenderer().render(plan, source: InMemoryImageSource(fixture.screenshots))
        #expect(PixelCompare.firstDifference(output, fixture.expected) == nil)
    }

    @Test("大标题收缩：第一张导航栏与后面不同，仍按多数结果识别")
    func firstHeaderDiffers() throws {
        let fixture = SyntheticScreenshots.make(firstHeaderDiffers: true)
        let result = try detector.detect(in: fixture.screenshots)
        #expect(abs(result.top - 60) <= 2)
    }

    @Test("半透明导航栏：透出内容的那几行不算固定区域")
    func translucentHeader() throws {
        let fixture = SyntheticScreenshots.make(translucentHeaderRows: 12)
        let result = try detector.detect(in: fixture.screenshots)
        #expect(abs(result.top - (60 - 12)) <= 2)
    }

    @Test("状态栏时间变化（顶部少量行不同）不影响识别")
    func statusBarChanges() throws {
        let fixture = SyntheticScreenshots.make()
        var shots = fixture.screenshots
        shots[2] = SyntheticScreenshots.drawImage(width: 300, height: 600) { ctx in
            SyntheticScreenshots.draw(fixture.screenshots[2], in: ctx, y: 0, canvasHeight: 600)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(SyntheticScreenshots.flipped(CGRect(x: 10, y: 4, width: 40, height: 10), canvasHeight: 600))
        }
        let result = try detector.detect(in: shots)
        #expect(abs(result.top - 60) <= 2)
    }

    @Test("截图完全相同（没有滚动）时不臆测固定区域")
    func identicalScreenshots() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 0])
        #expect(try detector.detect(in: fixture.screenshots) == .none)
    }
}

/// 「不能静默拼错」：要么偏移量正确，要么置信度低到会在编辑页标橙色。
func expectCorrectOrFlagged(_ result: OverlapResult, truth: Int, _ comment: Comment? = nil,
                            sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(result.offset == truth || result.confidence < StitchOptions().lowConfidenceThreshold,
            "offset \(result.offset) ≠ \(truth) 且置信度 \(result.confidence) 未标低 \(comment.map { "\($0)" } ?? "")",
            sourceLocation: sourceLocation)
}

@Suite("重叠检测（M1-2）")
struct OverlapDetectorTests {
    let detector = RowSignatureOverlapDetector()

    func detect(_ fixture: SyntheticScreenshots, _ i: Int, minimumOverlap: Int = 20) throws -> OverlapResult {
        try detector.detectOverlap(upper: fixture.screenshots[i], lower: fixture.screenshots[i + 1],
                                   fixed: fixture.fixed, minimumOverlap: minimumOverlap)
    }

    @Test("精确找出每对截图的偏移量")
    func exactOffsets() throws {
        let fixture = SyntheticScreenshots.make()
        for i in 0..<fixture.offsets.count {
            let result = try detect(fixture, i)
            #expect(result.offset == fixture.offsets[i], "第 \(i) 条拼缝")
            #expect(result.confidence >= 0.9)
        }
    }

    @Test("内容里有大段空白时仍然正确")
    func blankParagraphs() throws {
        let fixture = SyntheticScreenshots.make(blankRowsEvery: 120)
        for i in 0..<fixture.offsets.count {
            #expect(try detect(fixture, i).offset == fixture.offsets[i], "第 \(i) 条拼缝")
        }
    }

    @Test("两张图没有重叠：低置信度，并按「不重叠」处理，不丢内容")
    func noOverlapIsLowConfidence() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 2000])
        let result = try detect(fixture, 0)
        #expect(result.confidence < 0.6)
        #expect(result.offset == 600 - 60 - 50)
    }

    @Test("重叠只有 8 行（少于最小重叠）：低置信度")
    func tinyOverlapIsLowConfidence() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 490 - 8])
        #expect(try detect(fixture, 0).confidence < 0.6)
    }

    @Test("重复的列表行 / 相同气泡：无法唯一确定时必须标低置信度")
    func repeatedRowsAreFlagged() throws {
        // 第 250–1000 行是周期 80 的重复内容；第 1、2 张的重叠完全落在重复区内
        let fixture = SyntheticScreenshots.make(periodic: (250..<1000, 80))
        let ambiguous = try detect(fixture, 1)
        #expect(ambiguous.confidence < 0.6, "完全重复的重叠应当标橙")
        for i in 0..<fixture.offsets.count {
            expectCorrectOrFlagged(try detect(fixture, i), truth: fixture.offsets[i], "第 \(i) 条拼缝")
        }
    }

    @Test("滚动到底部回弹：最后一张下方露出空白，偏移量仍然正确")
    func bounceAtBottom() throws {
        // 内容到 1440 行为止，最后一张多滚了 40 行，露出回弹的空白
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 300, 550, 950, 990], blankRanges: [1440..<1480])
        let result = try detect(fixture, 3)
        #expect(result.offset == 40)
        #expect(result.confidence >= 0.6)
    }

    @Test("两张完全相同（停在原处又截了一张）：偏移量 0，不会重复")
    func identicalScreenshots() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 300, 300])
        let result = try detect(fixture, 1)
        #expect(result.offset == 0)
        #expect(result.confidence >= 0.9)
    }

    @Test("半透明导航栏：透出内容的行与固定区域检测配合后仍然正确或标橙")
    func translucentHeader() throws {
        let fixture = SyntheticScreenshots.make(translucentHeaderRows: 12)
        let fixed = try RowSignatureFixedRegionDetector().detect(in: fixture.screenshots)
        for i in 0..<fixture.offsets.count {
            let result = try detector.detectOverlap(upper: fixture.screenshots[i], lower: fixture.screenshots[i + 1],
                                                    fixed: fixed, minimumOverlap: 20)
            expectCorrectOrFlagged(result, truth: fixture.offsets[i], "第 \(i) 条拼缝")
        }
    }

    @Test("随机滚动距离 × 30 组：从不出现「拼错且高置信度」", arguments: 1...30)
    func neverSilentlyWrong(seed: Int) throws {
        var rng = SplitMix64(seed: UInt64(seed) &* 7919)
        var starts = [0]
        for _ in 0..<4 { starts.append(starts.last! + Int(rng.next() % 560) + 1) } // 1–560：包括无重叠
        let fixture = SyntheticScreenshots.make(contentStarts: starts, blankRowsEvery: seed % 3 == 0 ? 120 : 0, seed: UInt64(seed))
        for i in 0..<fixture.offsets.count {
            let truth = min(fixture.offsets[i], 490)
            let result = try detect(fixture, i)
            if fixture.offsets[i] <= 490 - 20 {
                expectCorrectOrFlagged(result, truth: truth, "seed \(seed) 第 \(i) 条")
            } else {
                // 重叠少于最小值或根本不重叠：只能标橙，且按不重叠处理
                #expect(result.confidence < 0.6 || result.offset == truth, "seed \(seed) 第 \(i) 条")
            }
        }
    }
}

@Suite("端到端：截图 → 长图（M1-2）")
struct StitchPipelineTests {
    func run(_ fixture: SyntheticScreenshots, analysisWidth: Int) async throws -> (StitchAnalysis, StitchPlan, CGImage) {
        let source = InMemoryImageSource(fixture.screenshots)
        var options = StitchOptions()
        options.analysisWidth = analysisWidth
        let pipeline = StitchPipeline()
        let analysis = try await pipeline.analyze(source, options: options)
        let plan = try pipeline.plan(analysis, options: options)
        return (analysis, plan, try pipeline.renderer.render(plan, source: source))
    }

    @Test("不缩小：自动检测后拼出的长图与原页面逐像素一致")
    func endToEnd() async throws {
        let fixture = SyntheticScreenshots.make()
        let (_, plan, output) = try await run(fixture, analysisWidth: 300)
        #expect(PixelCompare.firstDifference(output, fixture.expected) == nil)
        #expect(plan.seams.allSatisfy { !$0.isLowConfidence })
    }

    @Test("缩小 3 倍分析 + 原图精修：仍然逐像素一致", arguments: [
        "标准", "段落空白", "大标题收缩", "半透明导航栏", "无固定栏",
    ])
    func endToEndDownscaled(variant: String) async throws {
        let fixture: SyntheticScreenshots = switch variant {
        case "段落空白": .make(blankRowsEvery: 120)
        case "大标题收缩": .make(firstHeaderDiffers: true)
        case "半透明导航栏": .make(translucentHeaderRows: 12)
        case "无固定栏": .make(fixed: .none)
        default: .make()
        }
        let (analysis, plan, output) = try await run(fixture, analysisWidth: 100)
        for (i, overlap) in analysis.overlaps.enumerated() {
            expectCorrectOrFlagged(overlap, truth: fixture.offsets[i], "\(variant) 第 \(i) 条")
        }
        if plan.seams.allSatisfy({ !$0.isLowConfidence }) {
            #expect(PixelCompare.firstDifference(output, fixture.expected) == nil, "\(variant)")
        }
        #expect(analysis.overlaps.map(\.offset) == fixture.offsets, "\(variant)：理想情况下应全部正确")
    }

    @Test("周期重复内容经过管线：任何拼缝都不丢内容，无法确定的标橙")
    func periodicContentNeverDropsRows() async throws {
        let fixture = SyntheticScreenshots.make(periodic: (250..<1000, 80))
        let (analysis, plan, _) = try await run(fixture, analysisWidth: 100)
        for (i, overlap) in analysis.overlaps.enumerated() {
            #expect(overlap.offset >= fixture.offsets[i], "第 \(i) 条：\(overlap.offset) < \(fixture.offsets[i])，会丢内容")
            expectCorrectOrFlagged(overlap, truth: fixture.offsets[i], "第 \(i) 条")
        }
        #expect(plan.seams.contains { $0.isLowConfidence })
    }

    @Test("20 张 600 行截图：分析 < 1 秒")
    func performance() async throws {
        var starts = [0]
        for i in 0..<19 { starts.append(starts.last! + 200 + (i * 37) % 150) }
        let fixture = SyntheticScreenshots.make(contentStarts: starts)
        let clock = ContinuousClock()
        let elapsed = try await clock.measure {
            _ = try await StitchPipeline().analyze(InMemoryImageSource(fixture.screenshots))
        }
        #expect(elapsed < .seconds(1), "耗时 \(elapsed)")
    }

    @Test("真实尺寸 1179×2556 × 20 张：结果正确；release 构建下 < 1 秒")
    func realisticSize() async throws {
        var starts = [0]
        for i in 0..<19 { starts.append(starts.last! + 700 + (i * 131) % 800) }
        let fixture = SyntheticScreenshots.make(width: 1179, screenHeight: 2556, fixed: FixedRegions(top: 290, bottom: 250),
                                                contentStarts: starts)
        let source = InMemoryImageSource(fixture.screenshots)
        let clock = ContinuousClock()
        var analysis: StitchAnalysis?
        let elapsed = try await clock.measure { analysis = try await StitchPipeline().analyze(source) }
        print("[perf] 1179×2556 × 20 analyze: \(elapsed)")
        #expect(analysis?.overlaps.map(\.offset) == fixture.offsets)
        #expect(analysis?.fixedRegions == fixture.fixed)
        #if !DEBUG
        #expect(elapsed < .seconds(1), "耗时 \(elapsed)")
        #endif
    }

    @Test("抽样下标均匀且包含首尾")
    func sampleIndices() {
        #expect(StitchPipeline.sampleIndices(count: 3, samples: 8) == [0, 1, 2])
        let indices = StitchPipeline.sampleIndices(count: 100, samples: 8)
        #expect(indices.first == 0 && indices.last == 99 && indices.count == 8)
    }
}
