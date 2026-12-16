import CoreGraphics
import Foundation
import Testing
@testable import StitchKit

@Suite("悬浮 / 半透明条：拼缝避开，长图中间不夹栏（M1-overlay-bar）")
struct OverlayBandTests {
    func analyze(_ fixture: SyntheticScreenshots, detect: Bool = true, analysisWidth: Int = 100) async throws -> StitchAnalysis {
        var options = StitchOptions()
        options.analysisWidth = analysisWidth
        options.detectOverlayBands = detect
        return try await StitchPipeline().analyze(InMemoryImageSource(fixture.screenshots), options: options)
    }

    /// 非最后一张的底部栏、非第一张的顶部栏有没有进入长图
    func barRowsInMiddle(_ plan: StitchPlan, imageCount: Int, screenHeight: Int, barTop: Int, headerBottom: Int) -> [String] {
        plan.segments.compactMap { segment in
            if segment.sourceIndex < imageCount - 1, Int(segment.sourceRect.maxY) > barTop {
                return "第 \(segment.sourceIndex + 1) 张的悬浮栏（第 \(barTop) 行起）进入长图：\(segment.sourceRect)"
            }
            if segment.sourceIndex > 0, Int(segment.sourceRect.minY) < headerBottom {
                return "第 \(segment.sourceIndex + 1) 张的顶部（第 \(headerBottom) 行以上）进入长图：\(segment.sourceRect)"
            }
            return nil
        }
    }

    @Test("悬浮标签栏 + 顶部边缘模糊：偏移全对、长图中间不夹栏，栏以上的内容与原页面逐像素一致",
          arguments: [(40, 0), (40, 24), (70, 30), (28, 0)])
    func floatingBarStaysOutOfTheMiddle(_ barRows: Int, _ headerRows: Int) async throws {
        // 无顶部模糊时第 3 条拼缝只重叠 90 行：原来的做法把这里判成不重叠，上一张连同悬浮栏整屏放进长图。
        // 有顶部模糊时，避开模糊后的干净重叠要不少于最小重叠（40 行），否则按不重叠处理（见下一个测试）
        let fixture = headerRows == 0
            ? SyntheticScreenshots.make(floatingBarRows: barRows)
            : SyntheticScreenshots.make(contentStarts: [0, 300, 550, 870, 1070], floatingBarRows: barRows, floatingHeaderRows: headerRows)
        let analysis = try await analyze(fixture)
        #expect(analysis.overlaps.map(\.offset) == fixture.offsets)
        #expect(analysis.overlaps.allSatisfy { $0.confidence >= 0.6 }, "\(analysis.overlaps)")
        if headerRows == 0 {
            // 原来的结果把栏夹进中间（见对照组），这时必须改用测出的栏
            #expect(analysis.fixedRegions.bottom >= fixture.fixed.bottom + barRows)
        }

        let plan = try StitchPipeline().plan(analysis)
        let problems = barRowsInMiddle(plan, imageCount: fixture.screenshots.count, screenHeight: 600,
                                       barTop: 600 - fixture.fixed.bottom - barRows, headerBottom: fixture.fixed.top + headerRows)
        #expect(problems.isEmpty, "\(problems)")

        // 长图：最后一张的悬浮栏和底栏以上就是干净的原页面
        let output = try CoreGraphicsStitchRenderer().render(plan, source: InMemoryImageSource(fixture.screenshots))
        #expect(output.height == fixture.expected.height)
        let content = CGRect(x: 0, y: 0, width: output.width, height: output.height - fixture.fixed.bottom - barRows)
        let rendered = try #require(output.cropping(to: content)), truth = try #require(fixture.expected.cropping(to: content))
        if headerRows == 0 {
            #expect(PixelCompare.firstDifference(rendered, truth) == nil)
        } else {
            // 第一张的顶部模糊留在长图最上面（和固定栏同一口径），其下逐像素一致
            let first = CGFloat(fixture.fixed.top + headerRows)
            let below = CGRect(x: 0, y: first, width: content.width, height: content.height - first)
            #expect(PixelCompare.firstDifference(try #require(output.cropping(to: below)), try #require(fixture.expected.cropping(to: below))) == nil)
        }
    }

    @Test("避开栏后干净的重叠太短（26 行 < 40）：标橙并保留整屏，不丢内容，中间仍不夹栏")
    func tooShortAfterBandsKeepsEverything() async throws {
        let fixture = SyntheticScreenshots.make(floatingBarRows: 40, floatingHeaderRows: 24)
        let analysis = try await analyze(fixture)
        let scroll = 600 - analysis.fixedRegions.top - analysis.fixedRegions.bottom
        for (i, overlap) in analysis.overlaps.enumerated() where overlap.offset != fixture.offsets[i] {
            #expect(overlap.confidence < 0.6 && overlap.offset >= min(fixture.offsets[i], scroll), "第 \(i) 条：\(overlap)")
        }
        let plan = try StitchPipeline().plan(analysis)
        #expect(plan.seams.contains { $0.isLowConfidence })
        let problems = barRowsInMiddle(plan, imageCount: fixture.screenshots.count, screenHeight: 600,
                                       barTop: 600 - fixture.fixed.bottom - 40, headerBottom: fixture.fixed.top + 24)
        #expect(problems.isEmpty, "\(problems)")
    }

    @Test("半透明导航栏（顶栏下沿透出内容）：原来标橙的拼缝，识别后变为正确且可信；偏移都不变差")
    func translucentHeaderImproves() async throws {
        let fixture = SyntheticScreenshots.make(translucentHeaderRows: 12)
        let on = try await analyze(fixture, detect: true)
        let off = try await analyze(fixture, detect: false)
        #expect(on.overlaps.map(\.offset) == fixture.offsets)
        #expect(on.overlaps.allSatisfy { $0.confidence >= 0.6 })
        for (a, b) in zip(on.overlaps, off.overlaps) { #expect(a.confidence >= b.confidence) }
        #expect(on.fixedRegions == fixture.fixed, "顶栏透出内容的 12 行并入固定区域，正好是真实的顶栏")
    }

    @Test("原来的做法在这组样本上会把悬浮栏拼进长图中间（对照组，证明上面的测试确实覆盖了这个问题）")
    func withoutDetectionTheBarLeaks() async throws {
        let fixture = SyntheticScreenshots.make(floatingBarRows: 40)
        let analysis = try await analyze(fixture, detect: false)
        let plan = try StitchPipeline().plan(analysis)
        let problems = barRowsInMiddle(plan, imageCount: fixture.screenshots.count, screenHeight: 600,
                                       barTop: 600 - fixture.fixed.bottom - 40, headerBottom: fixture.fixed.top)
        #expect(!problems.isEmpty)
    }

    @Test("没有悬浮栏：识别开 / 关结果逐字相同（固定区域、偏移、置信度都不变）",
          arguments: ["标准", "段落空白", "大标题收缩", "无固定栏", "周期内容", "短重叠"])
    func noOverlayLeavesResultsUnchanged(_ variant: String) async throws {
        let fixture: SyntheticScreenshots = switch variant {
        case "段落空白": .make(blankRowsEvery: 120)
        case "大标题收缩": .make(firstHeaderDiffers: true)
        case "无固定栏": .make(fixed: .none)
        case "周期内容": .make(periodic: (250..<1000, 80))
        case "短重叠": .make(contentStarts: [0, 470, 940])
        default: .make()
        }
        for width in [100, 300] {
            let on = try await analyze(fixture, detect: true, analysisWidth: width)
            let off = try await analyze(fixture, detect: false, analysisWidth: width)
            #expect(on == off, "\(variant) 分析宽度 \(width)")
        }
    }

    @Test("有悬浮栏但现有结果已经避开（重叠都很长、拼缝都可信）：保持原结果不变")
    func barAlreadyAvoidedKeepsResults() async throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 150, 320, 480, 600], floatingBarRows: 30)
        let on = try await analyze(fixture, detect: true)
        let off = try await analyze(fixture, detect: false)
        #expect(off.overlaps.allSatisfy { $0.confidence >= 0.6 })
        #expect(on == off)
    }

    @Test("周期内容 + 悬浮栏：每条拼缝要么正确，要么标橙且不丢内容", arguments: 1...6)
    func periodicWithBarNeverSilentlyWrong(_ seed: Int) async throws {
        var rng = SplitMix64(seed: UInt64(seed) &* 104_729)
        var starts = [0]
        for _ in 0..<4 { starts.append(starts.last! + Int(rng.next() % 380) + 60) }
        let fixture = SyntheticScreenshots.make(contentStarts: starts, periodic: (200..<1400, 90), floatingBarRows: 40,
                                                seed: UInt64(seed))
        let analysis = try await analyze(fixture)
        let scroll = 600 - analysis.fixedRegions.top - analysis.fixedRegions.bottom
        for (i, overlap) in analysis.overlaps.enumerated() {
            if overlap.confidence >= 0.6 {
                #expect(overlap.offset == fixture.offsets[i], "seed \(seed) 第 \(i) 条：\(overlap.offset) ≠ \(fixture.offsets[i])")
            } else {
                #expect(overlap.offset >= min(fixture.offsets[i], scroll), "seed \(seed) 第 \(i) 条：标橙时不能丢内容")
            }
        }
    }

    @Test("测量：已知滚动距离时，上一张底部、下一张顶部被遮住的行数与栏的实际高度一致")
    func measurementMatchesBar() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 200], floatingBarRows: 40, floatingHeaderRows: 20)
        let upper = try LumaPlane(fixture.screenshots[0]), lower = try LumaPlane(fixture.screenshots[1])
        let measured = try #require(OverlayBands.measure(upper: upper, lower: lower, fixed: FixedRegions(top: 60, bottom: 50), shift: 200))
        // 栏的边缘允许 1 行抗锯齿
        #expect(abs((measured.bottom ?? 0) - 90) <= 1, "\(measured)")
        #expect(abs((measured.top ?? 0) - 80) <= 1, "\(measured)")
        // 位移错了：中间对不上，不给结果
        #expect(OverlayBands.measure(upper: upper, lower: lower, fixed: FixedRegions(top: 60, bottom: 50), shift: 170) == nil)
    }

    @Test("汇总：取上中位数；比冻结检测器多出的行太少时不改")
    func combineTakesUpperMedian() {
        let fixed = FixedRegions(top: 60, bottom: 50)
        let samples = [OverlayBands.Measurement(top: 70, bottom: 92), .init(top: 80, bottom: 90), .init(top: nil, bottom: 95)]
        #expect(OverlayBands.combine(samples, fixed: fixed, height: 600) == FixedRegions(top: 80, bottom: 92))
        #expect(OverlayBands.combine([.init(top: 61, bottom: 52)], fixed: fixed, height: 600) == nil)
        #expect(OverlayBands.combine([], fixed: fixed, height: 600) == nil)
    }

    @Test("屏幕固定的渐变透过内容（固定背景首页）：逐像素对不上，按形状比较后偏移全对、可信；有悬浮栏时中间不夹栏",
          arguments: [0, 40])
    func screenGradientStillAligns(_ barRows: Int) async throws {
        let fixture = SyntheticScreenshots.make(floatingBarRows: barRows, screenGradient: 0.035)
        let analysis = try await analyze(fixture)
        #expect(analysis.overlaps.map(\.offset) == fixture.offsets, "\(analysis.overlaps)")
        #expect(analysis.overlaps.allSatisfy { $0.confidence >= 0.6 }, "\(analysis.overlaps)")
        let plan = try StitchPipeline().plan(analysis)
        let problems = barRowsInMiddle(plan, imageCount: fixture.screenshots.count, screenHeight: 600,
                                       barTop: 600 - fixture.fixed.bottom - barRows, headerBottom: fixture.fixed.top)
        #expect(problems.isEmpty, "\(problems)")
    }

    @Test("周期内容 + 屏幕固定渐变（有 / 无悬浮栏）：按形状比较也不会静默拼错，要么正确，要么标橙且不丢内容",
          arguments: [0, 40], 1...6)
    func periodicWithGradientNeverSilentlyWrong(_ barRows: Int, _ seed: Int) async throws {
        var rng = SplitMix64(seed: UInt64(seed) &* 7_919)
        var starts = [0]
        for _ in 0..<4 { starts.append(starts.last! + Int(rng.next() % 380) + 60) }
        let fixture = SyntheticScreenshots.make(contentStarts: starts, periodic: (200..<1400, 90), floatingBarRows: barRows,
                                                screenGradient: 0.035, seed: UInt64(seed))
        let analysis = try await analyze(fixture)
        let scroll = 600 - analysis.fixedRegions.top - analysis.fixedRegions.bottom
        for (i, overlap) in analysis.overlaps.enumerated() {
            if overlap.confidence >= 0.6 {
                #expect(overlap.offset == fixture.offsets[i], "seed \(seed) 第 \(i) 条：\(overlap.offset) ≠ \(fixture.offsets[i])")
            } else {
                #expect(overlap.offset >= min(fixture.offsets[i], scroll), "seed \(seed) 第 \(i) 条：标橙时不能丢内容")
            }
        }
    }

    @Test("形状比较：亮度整体偏移、轻微增益算同一行；内容不同、被半透明栏盖住的行算不同；空白行只比平均亮度")
    func rowSimilarity() throws {
        let fixture = SyntheticScreenshots.make(contentStarts: [0, 200], floatingBarRows: 40, screenGradient: 0.035)
        let upper = try LumaPlane(fixture.screenshots[0]), lower = try LumaPlane(fixture.screenshots[1])
        let columns = 0..<285
        var same = 0, compared = 0
        for y in stride(from: 70, to: 300, by: 3) where lower.rowDetail(y) > 1 {
            compared += 1
            if RowSimilarity.compare(upper, y + 200, lower, y, columns: columns) == .same { same += 1 }
        }
        #expect(compared >= 40 && same == compared, "\(same)/\(compared)")
        // 错开 45 行（比最高的一行文字还高）：内容不同
        var wrong = 0
        for y in stride(from: 70, to: 300, by: 3) where lower.rowDetail(y) > 1 && upper.rowDetail(y + 245) > 1 {
            if RowSimilarity.compare(upper, y + 245, lower, y, columns: columns) == .same { wrong += 1 }
        }
        #expect(wrong <= 2, "\(wrong)")
        // 上一张被悬浮栏盖住的行（第 510–549 行）与下一张同一内容
        let covered = (515..<545).filter { RowSimilarity.compare(upper, $0, lower, $0 - 200, columns: columns) != .different }
        #expect(covered.count <= 3, "\(covered)")
    }

    @Test("StitchOptions 编码兼容：旧 JSON 没有 detectOverlayBands 时取 true；新字段能往返；原有字段缺少时照样报错")
    func optionsDecodeOldFormat() throws {
        // M1-overlay-bar 之前 StitchOptions 自动合成编码的格式（手动固定区域为 nil 时不写这个键）
        let old = """
        {"direction":"vertical","detectFixedRegions":false,"minimumOverlap":24,"analysisWidth":300,
         "lowConfidenceThreshold":0.5,"maximumOutputPixels":1000}
        """
        let decoded = try JSONDecoder().decode(StitchOptions.self, from: Data(old.utf8))
        var expected = StitchOptions()
        expected.detectFixedRegions = false
        expected.minimumOverlap = 24
        expected.analysisWidth = 300
        expected.lowConfidenceThreshold = 0.5
        expected.maximumOutputPixels = 1000
        #expect(decoded == expected)
        #expect(decoded.detectOverlayBands)

        var options = StitchOptions()
        options.detectOverlayBands = false
        options.manualFixedRegions = FixedRegions(top: 10, bottom: 20)
        #expect(try JSONDecoder().decode(StitchOptions.self, from: JSONEncoder().encode(options)) == options)

        let missingOldField = #"{"direction":"vertical","detectFixedRegions":true,"minimumOverlap":40,"analysisWidth":360,"lowConfidenceThreshold":0.6}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(StitchOptions.self, from: Data(missingOldField.utf8)) }
    }

    @Test("动态顶栏 + 悬浮玻璃底栏 + 大幅滑动（55% / 62% 屏高，Build 17 什么值得买）：两条拼缝都对且可信，长图中间不夹栏、内容逐像素一致")
    func largeScrollWithDynamicHeader() async throws {
        let fixed = FixedRegions(top: 120, bottom: 60)
        let fixture = SyntheticScreenshots.make(screenHeight: 1000, fixed: fixed, contentStarts: [0, 550, 1170],
                                                floatingBarRows: 70, floatingHeaderRows: 30, headerVariesPerShot: true)
        // 对照：原来的测量在上下各让出 25% 屏高后，滑动超过半屏时中间没有可比较的行，量不出栏
        let upper = try LumaPlane(fixture.screenshots[1]), lower = try LumaPlane(fixture.screenshots[2])
        #expect(OverlayBands.measure(upper: upper, lower: lower, fixed: .none, shift: 620) == nil)
        let match = try #require(CleanBandSearch.search(upper: upper, lower: lower, fixed: .none, minimumOverlap: 40))
        #expect(match.shift == 620, "\(match)")

        let analysis = try await StitchPipeline().analyze(InMemoryImageSource(fixture.screenshots))
        #expect(analysis.overlaps.map(\.offset) == fixture.offsets, "\(analysis)")
        #expect(analysis.overlaps.allSatisfy { $0.confidence >= 0.6 }, "\(analysis.overlaps)")
        #expect(analysis.fixedRegions.top >= fixed.top + 30 - 1 && analysis.fixedRegions.bottom >= fixed.bottom + 70 - 1, "\(analysis.fixedRegions)")

        let plan = try StitchPipeline().plan(analysis)
        let problems = barRowsInMiddle(plan, imageCount: 3, screenHeight: 1000,
                                       barTop: 1000 - fixed.bottom - 70, headerBottom: fixed.top + 30)
        #expect(problems.isEmpty, "\(problems)")
        let output = try CoreGraphicsStitchRenderer().render(plan, source: InMemoryImageSource(fixture.screenshots))
        #expect(output.height == fixture.expected.height)
        // 第一张的顶栏和边缘模糊留在最上面、最后一张的玻璃底栏留在最下面，中间逐像素等于原页面
        let first = CGFloat(fixed.top + 30)
        let middle = CGRect(x: 0, y: first, width: CGFloat(output.width), height: CGFloat(output.height - fixed.bottom - 70) - first)
        #expect(PixelCompare.firstDifference(try #require(output.cropping(to: middle)), try #require(fixture.expected.cropping(to: middle))) == nil)
    }

    @Test("干净带搜寻不认周期内容：另一个位置的干净带差不多长时放弃（宁可重复，不丢内容）", arguments: [40, 64, 90])
    func cleanBandRejectsPeriodic(_ period: Int) throws {
        let fixture = SyntheticScreenshots.make(screenHeight: 1000, fixed: FixedRegions(top: 120, bottom: 60), contentStarts: [0, 550],
                                                periodic: (range: 0..<1400, period: period), floatingBarRows: 70, floatingHeaderRows: 30)
        let upper = try LumaPlane(fixture.screenshots[0]), lower = try LumaPlane(fixture.screenshots[1])
        let match = CleanBandSearch.search(upper: upper, lower: lower, fixed: .none, minimumOverlap: 40)
        #expect(match == nil || match!.shift == 550, "周期 \(period)：\(String(describing: match))")
    }
}
