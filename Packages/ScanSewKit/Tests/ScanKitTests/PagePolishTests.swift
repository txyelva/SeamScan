import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import ScanKit

/// 整页修整（`PagePolish`）：合成书页上的去手指、净边、安全裁边、摆正、比例与文字框换算。
/// 合成页是 Core Text 排的汉字正文（见 `PolishSynth`），手指、床单、邻页残字都画在已知位置上。
/// 串行：多个线程同时首次排汉字时 CoreText 会卡在字体服务（fontd）上
@Suite("整页修整", .serialized)
struct PagePolishTests {
    @Test("正文边缘剪切及梯形补正后都垂直", arguments: [false, true])
    func residualBodyMargins(keystone: Bool) throws {
        let canvas = CGSize(width: 800, height: 1000)
        let leftSlope = 0.042
        let rightSlope = keystone ? -0.020 : leftSlope
        let rows: [CGRect] = (0..<16).map { index in
            let y = 270 + Double(index) * 32
            let left = 100 + (y - 500) * leftSlope
            let right = 700 + (y - 500) * rightSlope
            return CGRect(x: left, y: y - 8, width: right - left, height: 16)
        }
        let fit = try #require(BodyMargins(boxes: rows, candidates: Array(rows.indices), canvas: canvas))
        let correction = try #require(PageGeometry.residualBodyCorrection(fit, canvasHeight: canvas.height))
        #expect(correction.keystone == keystone)
        let first = try #require(rows.first)
        let last = try #require(rows.last)
        for edge in [\CGRect.minX, \CGRect.maxX] {
            let top = correction.transform.apply(first[keyPath: edge], first.midY)
            let bottom = correction.transform.apply(last[keyPath: edge], last.midY)
            let angle = abs(atan2(bottom.0 - top.0, bottom.1 - top.1)) * 180 / .pi
            #expect(angle < 0.3)
        }
    }

    // MARK: - 去手指

    @Test("贴边拇指（含指甲和指缘阴影）补成纸色；泛黄纸和红印不动；不阻断保存")
    func removesEdgeThumbKeepsYellowPaperAndSeal() throws {
        var o = PolishSynth.Options()
        o.paper = (0.93, 0.87, 0.70)
        let page = PolishSynth.flat(o)
        let input = PolishSynth.draw(on: page) { ctx in
            Scene.seal(ctx, x: 900, y: 600, size: 64, canvasHeight: 1400)
            Scene.finger(ctx, from: CGPoint(x: -60, y: 820), to: CGPoint(x: 92, y: 780), width: 74, canvasHeight: 1400)
        }
        let before = try Stats(input)
        #expect(before.skin > 3000, "合成手指应当可见")

        let result = try PagePolish().apply(to: input)
        let after = try Stats(result.image)
        #expect(result.report.fingers >= 1)
        #expect(!result.needsRetake, "页边的拇指不压正文，不应阻断保存")
        #expect(after.skin < 60, "手指残留 \(after.skin) px")
        #expect(Double(after.red) >= Double(before.red) * 0.9, "红印 \(before.red) → \(after.red)")
        #expect(Double(after.sealRed) >= Double(before.sealRed) * 0.9, "红印 \(before.sealRed) → \(after.sealRed)")
        #expect(Double(after.ink) >= Double(before.inkOutside(skinOf: before)) * 0.95, "正文墨迹 \(before.ink) → \(after.ink)")
        // 补上的是这张纸的颜色（泛黄不被提白），也没有灰圈 / 黑框
        let paper = after.paperColor
        #expect(abs(paper.r - 0.93 * 255) < 8 && abs(paper.g - 0.87 * 255) < 8 && abs(paper.b - 0.70 * 255) < 10,
                "纸色 \(paper)")
        let strip = after.darkFraction(x: 0..<Int(Double(after.width) * 0.1), y: 700 * after.height / 1400..<900 * after.height / 1400,
                                       below: 0.8 * after.paperLum)
        #expect(strip < 0.002, "拇指处留下灰圈 / 黑框：暗像素比例 \(strip)")
    }

    @Test("隔着一窄条床单伸进纸面的拇指也去掉，床单条一起清掉")
    func removesThumbAcrossNarrowStrip() throws {
        let page = PolishSynth.flat()
        let input = Scene.canvas(width: 1000, height: 1400) { ctx in
            Scene.gingham(ctx, CGRect(x: 0, y: 0, width: 1000, height: 1400))
            ctx.draw(page, in: CGRect(x: 9, y: 0, width: 991, height: 1400))
            Scene.finger(ctx, from: CGPoint(x: -50, y: 640), to: CGPoint(x: 96, y: 610), width: 70, canvasHeight: 1400)
        }
        let before = try Stats(input)
        #expect(before.blue > 5000)

        let result = try PagePolish().apply(to: input)
        let after = try Stats(result.image)
        #expect(result.report.fingers >= 1)
        #expect(!result.needsRetake)
        #expect(after.skin < 60, "手指残留 \(after.skin) px")
        #expect(after.blue < 60, "床单残留 \(after.blue) px")
        #expect(Double(after.ink) >= Double(try Stats(page).ink) * 0.95)
    }

    @Test("手指大面积压住正文时提示重拍")
    func fingerOverTextNeedsRetake() throws {
        let input = PolishSynth.draw(on: PolishSynth.flat()) { ctx in
            Scene.finger(ctx, from: CGPoint(x: 470, y: 1480), to: CGPoint(x: 520, y: 760), width: 130, canvasHeight: 1400)
        }
        let result = try PagePolish().apply(to: input)
        #expect(result.needsRetake)
        #expect(result.report.needsRetake)
    }

    @Test("关掉去手指·净边时不补、不裁")
    func cleanEdgesOffLeavesFinger() throws {
        let input = PolishSynth.draw(on: PolishSynth.flat()) { ctx in
            Scene.finger(ctx, from: CGPoint(x: -60, y: 820), to: CGPoint(x: 92, y: 780), width: 74, canvasHeight: 1400)
        }
        let result = try PagePolish().apply(to: input, options: .init(cleanEdges: false, straighten: true))
        #expect(result.report.fingers == 0)
        #expect(try Stats(result.image).skin > 3000)
    }

    // MARK: - 净边与安全裁边

    @Test("四角床单楔块、邻页残字裁掉；正文一行不丢、留自然页边")
    func cleansCornersAndNeighbourResidue() throws {
        let page = PolishSynth.flat()
        let input = Scene.canvas(width: 1000, height: 1400) { ctx in
            ctx.draw(page, in: CGRect(x: 0, y: 0, width: 1000, height: 1400))
            for corner in [(0.0, 0.0, 1.0, 1.0), (1000, 0, -1, 1), (0, 1400, 1, -1), (1000, 1400, -1, -1)] {
                let path = CGMutablePath()
                path.move(to: CGPoint(x: corner.0, y: corner.1))
                path.addLine(to: CGPoint(x: corner.0 + 130 * corner.2, y: corner.1))
                path.addLine(to: CGPoint(x: corner.0, y: corner.1 + 110 * corner.3))
                path.closeSubpath()
                ctx.saveGState()
                ctx.addPath(path)
                ctx.clip()
                Scene.gingham(ctx, CGRect(x: 0, y: 0, width: 1000, height: 1400))
                ctx.restoreGState()
            }
            Scene.neighbourResidue(ctx, gutterX: 30, height: 1400)
        }
        let before = try Stats(input)
        #expect(before.blue > 4000)

        let result = try PagePolish().apply(to: input)
        Scene.dump(input, "corners-in"); Scene.dump(result.image, "corners-out")
        let after = try Stats(result.image)
        #expect(after.blue < 60, "床单残留 \(after.blue) px")
        #expect(result.report.gutterTrimmed, "邻页残字应当裁掉")
        // 正文：22 行全在、墨迹不少（只算本页正文）
        let text = try Stats(page)
        #expect(Double(after.ink) >= Double(text.ink) * 0.97, "正文 \(text.ink) → \(after.ink)")
        #expect(after.lineCount == text.lineCount, "行数 \(text.lineCount) → \(after.lineCount)")
        // 留自然页边：左边第一笔墨迹离边至少 3%，残字列没有墨迹
        let first = try #require(after.firstInkColumn)
        #expect(Double(first) >= Double(after.width) * 0.03, "左页边只剩 \(first) px")
        #expect(result.report.insets[0] < 0.08, "左边裁了 \(result.report.insets[0])")
    }

    @Test("均匀的灰色中缝阴影不当背景裁掉")
    func keepsUniformGutterShadow() throws {
        let input = PolishSynth.draw(on: PolishSynth.flat()) { ctx in
            let colors = [CGColor(gray: 0, alpha: 0.38), CGColor(gray: 0, alpha: 0)] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2), colors: colors, locations: [0, 1])!
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 70, y: 0), options: [])
        }
        let result = try PagePolish().apply(to: input)
        #expect(!result.report.gutterTrimmed)
        #expect(result.report.insets[0] < 0.005, "灰阴影被裁 \(result.report.insets[0])")
        #expect(result.image.width >= input.width - 4)
    }

    @Test("端正干净的页面原样返回（同一个对象）")
    func cleanPageUnchanged() throws {
        let input = PolishSynth.flat()
        let result = try PagePolish().apply(to: input)
        #expect(result.image === input)
        #expect(!result.needsRetake)
        #expect(result.report.aspectScale == 1)
    }

    // MARK: - 横平竖直

    struct SkewCase: Sendable, CustomTestStringConvertible {
        var angle: Double
        var kind: String
        var testDescription: String { "\(kind) \(angle)°" }

        var options: PolishSynth.Options {
            var o = PolishSynth.Options()
            switch kind {
            case "版权页短行": o.shortLines = true; o.lines = 18
            case "红框扉页": o.frame = true; o.lines = 8; o.shortLines = true
            case "竖排目录": o.vertical = true; o.lines = 14
            default: break
            }
            return o
        }
    }

    @Test("3°–8° 倾斜的正文、短行、红框、竖排页：摆正后残余 < 0.5°", arguments: [
        SkewCase(angle: 3, kind: "正文"), SkewCase(angle: -6, kind: "正文"), SkewCase(angle: -5, kind: "版权页短行"),
        SkewCase(angle: 8, kind: "红框扉页"), SkewCase(angle: 4, kind: "竖排目录"), SkewCase(angle: -3.5, kind: "竖排目录"),
    ])
    func straightensSkew(_ c: SkewCase) throws {
        let input = PolishSynth.page(angle: c.angle, squash: 1, c.options)
        let polish = PagePolish()
        let before = try #require(polish.measureSkew(input))
        #expect(abs(abs(before.degrees) - abs(c.angle)) < 0.5, "测量 \(before.degrees)° ≠ \(c.angle)°")

        let result = try polish.apply(to: input)
        let after = try #require(polish.measureSkew(result.image))
        #expect(result.report.rotated)
        #expect(result.report.source == "text")
        #expect(abs(after.degrees) < 0.5, "残余 \(after.degrees)°")
        #expect(!result.needsRetake)
    }

    @Test("梯形透视（上窄下宽）+ 倾斜：文字行上下都摆平")
    func straightensKeystone() throws {
        let input = PolishSynth.page(angle: 2.5, squash: 1, keystone: 0.1)
        let result = try PagePolish().apply(to: input)
        #expect(result.report.rotated)
        let raster = try #require(PageRaster(result.image))
        let h = raster.height
        // 上半、下半分别测倾角
        for range in [0..<h / 2, h / 2..<h] {
            let part = try #require(result.image.cropping(to: CGRect(x: 0, y: range.lowerBound, width: raster.width, height: range.count)))
            let skew = try #require(PagePolish().measureSkew(part))
            #expect(abs(skew.degrees) < 0.6, "\(range) 残余 \(skew.degrees)°")
        }
    }

    @Test("横向压扁 15% 的横排正文：按方块字比例温和补回到正常范围；比例正常的页不动")
    func correctsAspect() throws {
        let polish = PagePolish()
        func ratio(_ image: CGImage) throws -> Double {
            // 和修整时一样在分析尺寸（长边 1200）上量
            let raster = try #require(PageRaster(image, maxLongSide: polish.analysisLongSide))
            let features = try #require(PageFeatures(raster))
            let ink = PagePolish.contentInk(features, region: features.pageRegion())
            return try #require(PageGeometry.glyphAspect(ink: ink, width: features.width, height: features.height)).ratio
        }
        let low = polish.glyphAspectReference * (1 - polish.aspectTolerance)
        let natural = try ratio(PolishSynth.flat())
        #expect(natural >= low, "合成方块字本身 \(natural) 应在正常范围")

        let input = PolishSynth.page(angle: 0, squash: 0.85)
        let squashed = try ratio(input)
        #expect(squashed < low - 0.03, "压扁后 \(squashed)")
        let result = try polish.apply(to: input)
        Scene.dump(input, "aspect-in"); Scene.dump(result.image, "aspect-out")
        // 拉回到正常范围的下沿（不按参考值硬拉）
        #expect(abs(result.report.aspectScale - low / squashed) < 0.02, "补正 \(result.report.aspectScale)")
        #expect(result.report.aspectScale > 1.03 && result.report.aspectScale <= 1 + polish.maximumAspectCorrection)
        let corrected = try ratio(result.image)
        #expect(abs(corrected - low) < 0.03, "补正后 \(corrected)")

        // 比例本来就正常时不动（正文、倾斜页）
        let tilted = try polish.apply(to: PolishSynth.page(angle: 4, squash: 1)).report.aspectScale
        let slightly = try polish.apply(to: PolishSynth.page(angle: 0, squash: 0.97)).report.aspectScale
        #expect(tilted == 1 && slightly == 1, "\(tilted) / \(slightly)")
    }

    @Test("所见即所得：审片预览（长边 1200）和保存时的大原图判断一致")
    func previewMatchesFullResolution() throws {
        var o = PolishSynth.Options()
        o.paper = (0.95, 0.91, 0.80)
        let base = PolishSynth.page(angle: -4, squash: 0.93, o)
        let preview = PolishSynth.draw(on: base) { ctx in
            Scene.finger(ctx, from: CGPoint(x: -60, y: 1300), to: CGPoint(x: 90, y: 1250), width: 70, canvasHeight: 1400)
        }
        // 保存时：同一页的 3 倍原图（预览就是它缩小来的）
        let full = Scene.canvas(width: preview.width * 3, height: preview.height * 3) { ctx in
            ctx.interpolationQuality = .high
            ctx.draw(preview, in: CGRect(x: 0, y: 0, width: preview.width * 3, height: preview.height * 3))
        }
        let small = try PagePolish().apply(to: preview)
        let large = try PagePolish().apply(to: full)
        let a = small.report, b = large.report
        #expect(a.source == b.source && a.fingers == b.fingers && a.needsRetake == b.needsRetake)
        #expect(abs((a.skew ?? 0) - (b.skew ?? 0)) < 0.1, "倾角 \(String(describing: a.skew)) / \(String(describing: b.skew))")
        #expect(abs(a.aspectScale - b.aspectScale) < 0.01, "比例 \(a.aspectScale) / \(b.aspectScale)")
        for k in 0..<4 { #expect(abs(a.insets[k] - b.insets[k]) < 0.004, "裁边 \(a.insets) / \(b.insets)") }
        let ratioSmall = Double(small.image.width) / Double(small.image.height)
        let ratioLarge = Double(large.image.width) / Double(large.image.height)
        #expect(abs(ratioSmall - ratioLarge) < 0.005)
        #expect(abs(Double(large.image.width) / Double(small.image.width) - 3) < 0.02)
    }

    /// 12 MP 性能：`SCANSEW_PERF_TEST=1 swift test --package-path Packages/ScanSewKit --filter polish12MP`
    /// （ScanKit 调试版也按 -O 编译）。分析在 1200 px 上做，全分辨率只做一次重采样和补纸
    @Test("12 MP 整页修整耗时", .enabled(if: ProcessInfo.processInfo.environment["SCANSEW_PERF_TEST"] != nil))
    func polish12MP() throws {
        var o = PolishSynth.Options()
        o.width = 3024; o.height = 4032; o.fontSize = 100; o.lines = 22
        let base = PolishSynth.page(angle: 4, squash: 1, o)
        let input = PolishSynth.draw(on: base) { ctx in
            Scene.finger(ctx, from: CGPoint(x: -180, y: 3500), to: CGPoint(x: 260, y: 3380), width: 220, canvasHeight: 4032)
        }
        let polish = PagePolish()
        _ = try polish.apply(to: input)
        var times: [Double] = []
        for _ in 0..<3 {
            let start = Date()
            let result = try polish.apply(to: input)
            times.append(Date().timeIntervalSince(start))
            #expect(result.report.rotated && result.report.fingers >= 1)
        }
        let best = times.min()!
        print("[perf] polish 12MP best \(Int(best * 1000)) ms, runs \(times.map { Int($0 * 1000) })")
        #expect(best < 1.5, "12 MP 整页修整 \(best) s")
    }

    // MARK: - 文字框换算

    @Test("摆正后再压平：识别框换算到显示页上的误差 ≤ 2 px")
    func recognitionBoxesStayAligned() throws {
        var o = PolishSynth.Options()
        o.markers = [(2, 3), (2, 18), (7, 10), (11, 2), (11, 19), (16, 8), (20, 4), (20, 17)]
        let input = PolishSynth.page(angle: 4, squash: 1, curve: 26, o)
        let polished = try PagePolish().apply(to: input).image
        let markersBefore = Scene.greenGlyphs(polished)
        #expect(markersBefore.count == o.markers.count, "修整后找到 \(markersBefore.count) 个标记字")

        // 修整后的图就是识别用的图；压平模型建立在它上面
        let mapping = try #require(Dewarp().mapping(for: polished), "弯曲页应当压平")
        let flattened = try Dewarp().apply(polished, mapping: mapping)
        let markersAfter = Scene.greenGlyphs(flattened)
        #expect(markersAfter.count == o.markers.count)

        for box in markersBefore {
            // 识别框按一整个字的框换算
            let predicted = mapping.outputRect(forSourceRect: box)
            let actual = try #require(markersAfter.min { hypot($0.midX - predicted.midX, $0.midY - predicted.midY)
                < hypot($1.midX - predicted.midX, $1.midY - predicted.midY) })
            #expect(abs(predicted.midY - actual.midY) <= 2, "纵向误差 \(predicted.midY - actual.midY) px")
            #expect(abs(predicted.midX - actual.midX) <= 2, "横向误差 \(predicted.midX - actual.midX) px")
        }
        // 识别框是一行一行的：修整后每个标记字的框高不超过 1.25 个字高（没有斜着跨两行）
        for box in markersBefore {
            #expect(box.height <= o.fontSize * 1.25, "框高 \(box.height)")
        }
    }
}

// MARK: - 合成场景

enum Scene {
    /// 设了 SCANSEW_POLISH_DEBUG_DIR 时把合成输入 / 输出写出来看
    static func dump(_ image: CGImage, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SCANSEW_POLISH_DEBUG_DIR"] else { return }
        try? PolishFixtures.writeJPEG(image, to: URL(fileURLWithPath: dir).appending(path: "\(name).jpg"))
    }

    static func canvas(width: Int, height: Int, _ body: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        body(ctx)
        return ctx.makeImage()!
    }

    /// 蓝白格子床单
    static func gingham(_ ctx: CGContext, _ rect: CGRect) {
        ctx.setFillColor(red: 0.92, green: 0.94, blue: 0.98, alpha: 1)
        ctx.fill(rect)
        ctx.setFillColor(red: 0.25, green: 0.42, blue: 0.80, alpha: 0.6)
        var x = rect.minX
        while x < rect.maxX { ctx.fill(CGRect(x: x, y: rect.minY, width: 14, height: rect.height)); x += 28 }
        var y = rect.minY
        while y < rect.maxY { ctx.fill(CGRect(x: rect.minX, y: y, width: rect.width, height: 14)); y += 28 }
    }

    /// 手指（左上角原点的坐标）：肤色、指缘阴影、指尖处的指甲
    static func finger(_ ctx: CGContext, from base: CGPoint, to tip: CGPoint, width: CGFloat, canvasHeight h: CGFloat) {
        let b = CGPoint(x: base.x, y: h - base.y), t = CGPoint(x: tip.x, y: h - tip.y)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 14, color: CGColor(red: 0.2, green: 0.18, blue: 0.16, alpha: 0.7))
        ctx.setStrokeColor(red: 0.87, green: 0.64, blue: 0.53, alpha: 1)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.move(to: b)
        ctx.addLine(to: t)
        ctx.strokePath()
        ctx.restoreGState()
        // 指甲：指尖处偏白的粉色椭圆
        let d = hypot(t.x - b.x, t.y - b.y)
        let u = CGPoint(x: (t.x - b.x) / d, y: (t.y - b.y) / d)
        let c = CGPoint(x: t.x - u.x * width * 0.18, y: t.y - u.y * width * 0.18)
        ctx.setFillColor(red: 0.95, green: 0.82, blue: 0.78, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: c.x - width * 0.3, y: c.y - width * 0.26, width: width * 0.6, height: width * 0.52))
    }

    /// 红色印章（左上角原点）
    static func seal(_ ctx: CGContext, x: CGFloat, y: CGFloat, size: CGFloat, canvasHeight h: CGFloat) {
        let rect = CGRect(x: x, y: h - y - size, width: size, height: size)
        ctx.setFillColor(red: 0.80, green: 0.10, blue: 0.12, alpha: 1)
        ctx.fill(rect)
        ctx.setStrokeColor(red: 0.97, green: 0.93, blue: 0.85, alpha: 1)
        ctx.setLineWidth(5)
        ctx.stroke(rect.insetBy(dx: 12, dy: 12))
        ctx.move(to: CGPoint(x: rect.midX, y: rect.minY + 12))
        ctx.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - 12))
        ctx.strokePath()
    }

    /// 左边贴边的邻页：被截断的几列字 + 一条中缝暗线
    static func neighbourResidue(_ ctx: CGContext, gutterX: CGFloat, height h: CGFloat) {
        PolishSynth.typesetting.lock()
        defer { PolishSynth.typesetting.unlock() }
        ctx.setFillColor(red: 0.97, green: 0.95, blue: 0.90, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: gutterX + 4, height: h))
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: gutterX - 8, height: h))
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 34, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
        ]
        for row in 0..<22 {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "侠客行", attributes: attributes))
            ctx.textPosition = CGPoint(x: -70, y: h * 0.9 - CGFloat(row) * 56)
            CTLineDraw(line, ctx)
        }
        ctx.restoreGState()
        ctx.setFillColor(red: 0.35, green: 0.33, blue: 0.30, alpha: 1)
        ctx.fill(CGRect(x: gutterX, y: 0, width: 3, height: h))
    }

    /// 绿色标记字的外接框（左上角原点，像素）：绿像素膨胀后连通
    static func greenGlyphs(_ image: CGImage) -> [CGRect] {
        guard let raster = PageRaster(image) else { return [] }
        let w = raster.width, h = raster.height
        var mask = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) {
            let r = Int(raster.pixels[i * 4]), g = Int(raster.pixels[i * 4 + 1]), b = Int(raster.pixels[i * 4 + 2])
            mask[i] = g - r > 40 && g - b > 30
        }
        let grown = PageFeatures.morph(mask, width: w, height: h, radius: 5, dilate: true)
        var label = [Int32](repeating: -1, count: w * h)
        var boxes: [CGRect] = []
        for start in 0..<(w * h) where grown[start] && label[start] < 0 {
            var stack = [start]
            label[start] = Int32(boxes.count)
            var minX = w, minY = h, maxX = -1, maxY = -1, count = 0
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                if mask[i] { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y); count += 1 }
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                    let j = ny * w + nx
                    if grown[j], label[j] < 0 { label[j] = label[start]; stack.append(j) }
                }
            }
            if count >= 40 {
                boxes.append(CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
            } else {
                boxes.append(.null)
            }
        }
        return boxes.filter { !$0.isNull }
    }
}

/// 输出图的像素统计
struct Stats {
    let width: Int
    let height: Int
    let raster: PageRaster
    var skin = 0
    var blue = 0
    var red = 0
    var ink = 0
    var skinMask: [Bool]
    var paperColor: (r: Double, g: Double, b: Double) = (0, 0, 0)
    var paperLum = 0.0

    init(_ image: CGImage) throws {
        let raster = try #require(PageRaster(image))
        self.raster = raster
        width = raster.width
        height = raster.height
        skinMask = [Bool](repeating: false, count: width * height)
        var lums: [(Double, Int)] = []
        let p = raster.pixels
        for i in 0..<(width * height) {
            let r = Double(p[i * 4]), g = Double(p[i * 4 + 1]), b = Double(p[i * 4 + 2])
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            if r - g >= 35, g - b >= 12, r >= 150, r < 245 { skin += 1; skinMask[i] = true }
            if b - r >= 45, b - g >= 15 { blue += 1 }
            if r >= 140, g < 90, b < 90 { red += 1 }
            if lum < 110, abs(r - b) < 40 { ink += 1 }
            if i % 7 == 0 { lums.append((lum, i)) }
        }
        lums.sort { $0.0 < $1.0 }
        let top = lums[(lums.count * 3 / 5)..<(lums.count * 9 / 10)]
        var sr = 0.0, sg = 0.0, sb = 0.0
        for (_, i) in top { sr += Double(p[i * 4]); sg += Double(p[i * 4 + 1]); sb += Double(p[i * 4 + 2]) }
        let n = Double(top.count)
        paperColor = (sr / n, sg / n, sb / n)
        paperLum = 0.299 * paperColor.r + 0.587 * paperColor.g + 0.114 * paperColor.b
    }

    /// 印章、红框：饱和的红色连通块（不碰图边 6% 以内：贴边的红是手指、指缘阴影）
    var sealRed: Int {
        let w = width, h = height, p = raster.pixels
        var mask = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) {
            let r = Int(p[i * 4]), g = Int(p[i * 4 + 1]), b = Int(p[i * 4 + 2])
            mask[i] = r >= 120 && r - max(g, b) >= 70 && g - b < 35
        }
        let grown = PageFeatures.morph(mask, width: w, height: h, radius: 3, dilate: true)
        let bx = max(2, w * 6 / 100), by = max(2, h * 6 / 100)
        var seen = [Bool](repeating: false, count: w * h)
        var total = 0
        for start in 0..<(w * h) where grown[start] && !seen[start] {
            var stack = [start], count = 0, touches = false
            seen[start] = true
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                if mask[i] { count += 1 }
                if x < bx || x >= w - bx || y < by || y >= h - by { touches = true }
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                    let j = ny * w + nx
                    if grown[j], !seen[j] { seen[j] = true; stack.append(j) }
                }
            }
            if !touches, count >= 60 { total += count }
        }
        return total
    }

    /// 不在手指上的墨迹（输入图里手指的阴影边不算正文）
    func inkOutside(skinOf other: Stats) -> Int {
        let grown = PageFeatures.morph(other.skinMask, width: width, height: height, radius: 12, dilate: true)
        var count = 0
        for i in 0..<(width * height) where !grown[i] {
            let r = Double(raster.pixels[i * 4]), g = Double(raster.pixels[i * 4 + 1]), b = Double(raster.pixels[i * 4 + 2])
            if 0.299 * r + 0.587 * g + 0.114 * b < 110, abs(r - b) < 40 { count += 1 }
        }
        return count
    }

    func darkFraction(x: Range<Int>, y: Range<Int>, below threshold: Double) -> Double {
        var dark = 0, total = 0
        for yy in y where yy < height {
            for xx in x where xx < width {
                let i = (yy * width + xx) * 4
                let lum = 0.299 * Double(raster.pixels[i]) + 0.587 * Double(raster.pixels[i + 1]) + 0.114 * Double(raster.pixels[i + 2])
                total += 1
                if lum < threshold { dark += 1 }
            }
        }
        return total == 0 ? 0 : Double(dark) / Double(total)
    }

    private func isInk(_ i: Int) -> Bool {
        let r = Double(raster.pixels[i * 4]), g = Double(raster.pixels[i * 4 + 1]), b = Double(raster.pixels[i * 4 + 2])
        return 0.299 * r + 0.587 * g + 0.114 * b < 110
    }

    var firstInkColumn: Int? {
        for x in 0..<width {
            var count = 0
            for y in 0..<height where isInk(y * width + x) { count += 1 }
            if count >= 3 { return x }
        }
        return nil
    }

    /// 横排文字行数（行投影里的墨迹带）
    var lineCount: Int {
        var rows = [Int](repeating: 0, count: height)
        for y in 0..<height { for x in 0..<width where isInk(y * width + x) { rows[y] += 1 } }
        let threshold = max(4, (rows.max() ?? 0) / 20)
        var bands = 0, inside = false, gap = 0
        for v in rows {
            if v >= threshold {
                if !inside { bands += 1; inside = true }
                gap = 0
            } else if inside {
                gap += 1
                if gap >= 4 { inside = false }
            }
        }
        return bands
    }
}
