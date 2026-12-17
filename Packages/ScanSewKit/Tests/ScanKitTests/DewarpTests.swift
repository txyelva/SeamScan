import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import Testing
import struct Vision.RecognizeTextRequest
@testable import ScanKit

/// 合成弯曲页：先渲染平直的文字页，再按「中缝在右侧」的抛物线把每一列往下推。
/// 弯曲量 dy(x, y) = A·(x/W)²·(0.75 + 0.5·y/H)，A = 3% 页高：越靠中缝越弯，页面下方比上方弯得多（透视）。
struct SynthCurvedPage {
    /// Core Text 排版串行做：并行测试同时向字体服务（fontd）取字体属性，实测会全部卡在 XPC 等待里
    static let typesetLock = NSLock()
    static let width = 1000, height = 1400
    static let fontSize: CGFloat = 24
    /// 默认 15 行、行距 80
    static let lineTops = tops(pitch: 80)
    static func tops(pitch: Int, from first: Int = 100, to last: Int = 1300) -> [Int] { Array(stride(from: first, to: last, by: pitch)) }

    let lineTops: [Int]
    let typeface: CTFont
    let flat: RGBAImage
    let curved: RGBAImage
    let lines: [String]
    var truthText: String { lines.joined() }

    /// - Parameters:
    ///   - amplitude: 最大弯曲（占页高）
    ///   - gutterShade: 中缝侧变暗的比例
    ///   - alternating: 相邻两行朝相反方向弯（不可能是一张纸）
    ///   - spineWidth: > 0 时弯曲集中在靠中缝的这一段页宽里（指数形状，书脊附近急弯），而不是整页抛物线
    ///   - pitch: 行距（默认 80；34 是密排，位移大于行距）
    ///   - spineOnLeft: 中缝在左侧（跨页的右页）
    ///   - firstTop, lastTop: 第一行基线的位置、最后一行基线的上限（默认上下各留约 100 px 页边）
    init(amplitude: Double = 0.03, gutterShade: Float = 0, alternating: Bool = false, spineWidth: Double = 0,
         pitch: Int = 80, spineOnLeft: Bool = false, firstTop: Int = 100, lastTop: Int = 1300, referenceFont: CTFont? = nil) {
        let lineTops = Self.tops(pitch: pitch, from: firstTop, to: lastTop)
        self.lineTops = lineTops
        let w = Self.width, h = Self.height
        Self.typesetLock.lock()
        defer { Self.typesetLock.unlock() }
        // 每行是完整的句子（两句相连），宽度约占页宽 85%，一直写到靠近中缝。不用句子碎片：Vision 会按语言习惯「纠正」碎片，平直页都认不全
        let font = referenceFont ?? CTFontCreateWithName("PingFang SC" as CFString, Self.fontSize, nil)
        typeface = font
        func width(_ text: String) -> Double {
            let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed), nil, nil, nil)
        }
        let sentences = SynthPage.truthLines
        var lines: [String] = []
        for i in 0..<lineTops.count {
            let pair = sentences[i % sentences.count] + sentences[(i + 1) % sentences.count]
            lines.append(width(pair) <= Double(w) * 0.9 ? pair : sentences[i % sentences.count])
        }
        self.lines = lines
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        buffer.withUnsafeMutableBytes { bytes in
            let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(srgbRed: 0.97, green: 0.96, blue: 0.94, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            for (i, line) in lines.enumerated() {
                let attributed = NSAttributedString(string: line, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1),
                ])
                ctx.textPosition = CGPoint(x: 50, y: CGFloat(h - lineTops[i]))
                CTLineDraw(CTLineCreateWithAttributedString(attributed), ctx)
            }
        }
        flat = RGBAImage(width: w, height: h, pixels: buffer)
        // 弯曲：输出 (x, y) 取平直图 (x, y − dy)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let a = amplitude * Double(h)
        for x in 0..<w {
            let u = spineOnLeft ? 1 - Double(x) / Double(w) : Double(x) / Double(w)
            let shade = 1 - gutterShade * Float(u * u * u)
            for y in 0..<h {
                let profile = spineWidth > 0
                    ? (exp((u - 1) / spineWidth) - exp(-1 / spineWidth)) / (1 - exp(-1 / spineWidth))
                    : u * u
                var dy = a * profile * (0.75 + 0.5 * Double(y) / Double(h))
                if alternating, (lineTops.firstIndex { y < $0 + pitch / 2 } ?? 0) % 2 == 1 { dy = -dy }
                let sy = Double(y) - dy
                let y0 = Int(sy.rounded(.down)), t = Float(sy - Double(y0))
                let p0 = max(0, min(h - 1, y0)), p1 = max(0, min(h - 1, y0 + 1))
                for c in 0..<3 {
                    let v = Float(buffer[(p0 * w + x) * 4 + c]) * (1 - t) + Float(buffer[(p1 * w + x) * 4 + c]) * t
                    out[(y * w + x) * 4 + c] = UInt8((v * shade).rounded())
                }
                out[(y * w + x) * 4 + 3] = 255
            }
        }
        curved = RGBAImage(width: w, height: h, pixels: out)
    }

    /// 每行文字相对平直原图的纵向偏移，按 40 px 宽的纵条测（墨迹行投影互相关，亚像素）。
    /// 返回每行「偏移对 x 做直线拟合后的最大残差」——行是直的（允许整体平移和轻微倾斜）时接近 0。
    static func lineResiduals(_ image: RGBAImage, reference: RGBAImage, search: Int = 30, tops: [Int] = lineTops) -> [Double] {
        let w = image.width
        // 墨迹按本列纸面亮度的比例算，中缝侧变暗不会被当成墨迹
        func paperLevels(_ img: RGBAImage) -> [Double] {
            (0..<w).map { x in (0..<img.height).reduce(0) { max($0, img.luma($1 * w + x)) } }
        }
        let paperImage = paperLevels(image), paperReference = paperLevels(reference)
        func ink(_ img: RGBAImage, _ paper: [Double], _ x: Int, _ y: Int) -> Double {
            guard y >= 0, y < img.height else { return 0 }
            return max(0, 0.8 - img.luma(y * w + x) / max(1, paper[x])) * 255
        }
        var residuals: [Double] = []
        let pitch = tops.count > 1 ? tops[1] - tops[0] : 80
        for top in tops {
            // 行距大时多带上下留白；密排时只取字身（基线上 26、下 6），不碰相邻行
            let band = pitch >= 60 ? (top - 34)..<(top + 10) : (top - 26)..<(top + 6)
            var points: [(Double, Double)] = []
            var x0 = 0
            while x0 + 40 <= w {
                let xs = x0..<(x0 + 40)
                let ref = band.map { y in xs.reduce(0) { $0 + ink(reference, paperReference, $1, y) } }
                if ref.reduce(0, +) > 1500 {
                    var costs: [Double] = []
                    for s in -search...search {
                        var cost = 0.0
                        for (k, y) in band.enumerated() {
                            let v = xs.reduce(0) { $0 + ink(image, paperImage, $1, y + s) }
                            cost += abs(v - ref[k])
                        }
                        costs.append(cost)
                    }
                    let best = costs.indices.min { costs[$0] < costs[$1] }!
                    var shift = Double(best - search)
                    if best > 0, best < costs.count - 1 {
                        let l = costs[best - 1], c = costs[best], r = costs[best + 1]
                        let denom = l - 2 * c + r
                        if denom > 0 { shift += 0.5 * (l - r) / denom }
                    }
                    points.append((Double(x0 + 20), shift))
                }
                x0 += 40
            }
            guard points.count >= 4 else { continue }
            let n = Double(points.count)
            let mx = points.reduce(0) { $0 + $1.0 } / n, my = points.reduce(0) { $0 + $1.1 } / n
            let sxy = points.reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) }
            let sxx = points.reduce(0) { $0 + ($1.0 - mx) * ($1.0 - mx) }
            let slope = sxx > 0 ? sxy / sxx : 0
            residuals.append(points.map { abs($0.1 - (my + slope * ($0.0 - mx))) }.max()!)
        }
        return residuals
    }
}

@Suite("去弯曲（M6-4）")
struct DewarpTests {
    /// (弯曲幅度占页高, 中缝侧变暗, 书脊急弯宽度)：书脊急弯宽度 0 = 整页抛物线；0.08 = 弯曲集中在靠中缝 8% 页宽里
    static let curls: [(Double, Float, Double)] = [
        (0.03, 0, 0), (0.03, 0.35, 0), (0.015, 0, 0),
        (0.03, 0, 0.15), (0.03, 0, 0.08), (0.05, 0, 0.08), (0.03, 0.35, 0.08), (0.02, 0, 0.05),
    ]

    @Test("压平后每行残差 ≤ 2 px，一行不丢（整页抛物线弯曲、书脊附近急弯）", arguments: curls)
    func flattensCurvedLines(_ amplitude: Double, _ shade: Float, _ spine: Double) throws {
        let page = SynthCurvedPage(amplitude: amplitude, gutterShade: shade, spineWidth: spine)
        let analysis = try #require(Dewarp().analyze(page.curved.makeImage()), "没有找到足够的文字行")
        #expect(analysis.lineCount >= 10, "只找到 \(analysis.lineCount) 行")
        let output = RGBAImage(try Dewarp().apply(page.curved.makeImage()))
        let residuals = SynthCurvedPage.lineResiduals(output, reference: page.flat, search: 60)
        // 每一行都要在原位置附近找得到（丢行、并行、行错位都会让这一行测不到）
        #expect(residuals.count == SynthCurvedPage.lineTops.count, "能测到的行 \(residuals.count)")
        let worst = residuals.max() ?? .infinity
        print(String(format: "[dewarp] 弯曲 %.3f 阴影 %.2f 书脊 %.2f：%d 行，最大残差 %.2f px，均值 %.2f", amplitude, Double(shade), spine, residuals.count, worst, residuals.reduce(0, +) / Double(max(1, residuals.count))))
        #expect(worst <= 2, "最大残差 \(worst)，各行 \(residuals.map { String(format: "%.2f", $0) })")
    }

    @Test("对照：不压平时残差明显超过 2 px", arguments: [0.0, 0.08])
    func curvedBaselineIsActuallyCurved(_ spine: Double) {
        // 测量本身：用平直原图对自己是 0；弯曲图的行偏移超出 ±30 搜索范围时也不会被误测成直线
        let page = SynthCurvedPage(spineWidth: spine)
        let selfResidual = SynthCurvedPage.lineResiduals(page.flat, reference: page.flat).max() ?? .infinity
        #expect(selfResidual <= 0.2)
        let curvedResidual = SynthCurvedPage.lineResiduals(page.curved, reference: page.flat, search: 60).max() ?? 0
        #expect(curvedResidual > 5, "弯曲图残差 \(curvedResidual)")
    }

    @Test("OCR 不低于压平前（整页弯曲、书脊急弯 5% 页高）", arguments: [(0.03, 0.0), (0.05, 0.08)])
    func ocrDoesNotDegrade(_ amplitude: Double, _ spine: Double) async throws {
        let page = SynthCurvedPage(amplitude: amplitude, spineWidth: spine)
        var input = RecognizedText.empty, output = RecognizedText.empty
        let before = try await ScanMetrics.ocrAccuracy(page.curved.makeImage(), truth: page.truthText) { input = $0 }
        let flattened = try Dewarp().apply(page.curved.makeImage())
        let after = try await ScanMetrics.ocrAccuracy(flattened, truth: page.truthText) { output = $0 }
        print(String(format: "[dewarp] OCR 弯曲 %.2f 书脊 %.2f：%.4f → %.4f", amplitude, spine, before, after))
        if amplitude == 0.03, spine == 0, after < before {
            reportOCRDifference(page, flattened: flattened, input: input, output: output)
        }
        #expect(after >= before, "\(before) → \(after)")
    }

    private func reportOCRDifference(_ page: SynthCurvedPage, flattened: CGImage,
                                     input: RecognizedText, output: RecognizedText) {
        func hash(_ bytes: Data) -> String {
            SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }
        func pixels(_ image: RGBAImage) -> String {
            // noneSkipLast 的占位字节无图像含义，统一为不透明再比较。
            var bytes = image.pixels
            for i in stride(from: 3, to: bytes.count, by: 4) { bytes[i] = 255 }
            return hash(Data(bytes))
        }
        let version = CTFontCopyName(page.typeface, kCTFontVersionNameKey) as String? ?? "unknown"
        print("[dewarp-diff] \(ProcessInfo.processInfo.operatingSystemVersionString) font=\(CTFontCopyPostScriptName(page.typeface)) \(version) \(CTFontGetSize(page.typeface))pt")
        print("[dewarp-diff] Vision RecognizeTextRequest \(RecognizeTextRequest().revision) accurate correction=true \(VisionTextRecognizer.defaultLanguages)")
        print("[dewarp-diff] SHA256 truthUTF8=\(hash(Data(page.truthText.utf8))) flat=\(pixels(page.flat)) curved=\(pixels(page.curved)) flattened=\(pixels(RGBAImage(flattened)))")

        func characters(_ text: String) -> [Character] { Array(text.filter { !$0.isWhitespace }) }
        func line(_ result: RecognizedText, at index: Int) -> String {
            var end = 0
            for (i, row) in result.lines.enumerated() {
                end += characters(row.text).count
                if index < end || i == result.lines.count - 1 {
                    return "line=\(i) box=\(row.boundingBox) confidence=\(row.confidence)"
                }
            }
            return "no lines"
        }
        let truth = characters(page.truthText)
        // 与评分相同，位置从 0 开始且忽略空白。替换会同时列出真值缺字和识别多字。
        for (stage, result) in [("before", input), ("after", output)] {
            let edits = characters(result.plainText).difference(from: truth)
            for edit in edits.prefix(8) {
                let side: String, index: Int, glyph: Character
                switch edit {
                case let .remove(i, c, _): (side, index, glyph) = ("truth", i, c)
                case let .insert(i, c, _): (side, index, glyph) = ("ocr", i, c)
                }
                let codes = glyph.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: "+")
                print("[dewarp-diff] \(stage) \(side)[\(index)]=\(glyph) \(codes) before:\(line(input, at: index)) after:\(line(output, at: index))")
            }
        }
    }

    /// 总装复核（build/acceptance/m6/dewarp-review）发现的两个问题：
    /// 中缝在左时把弯的一侧当成平的（参考列选到了文字范围外）；密排页位移大于行距时，首末行外的渐变让映射反向。
    @Test("密排（行距 34 < 位移 42）、中缝在左或右：压平方向正确、每行残差 ≤ 2 px、不丢行", arguments: [false, true])
    func denseLinesEitherSide(_ spineOnLeft: Bool) throws {
        let page = SynthCurvedPage(pitch: 34, spineOnLeft: spineOnLeft)
        let analysis = try #require(Dewarp().analyze(page.curved.makeImage()), "没有找到足够的文字行")
        // 平的一侧不动，弯的一侧位移接近真值（中缝处 42 × 1.25 ≈ 52 px，文字最靠中缝处约 30–45 px）
        let middle = analysis.lineCount / 2
        let spineX = spineOnLeft ? 60.0 : 940.0, flatX = spineOnLeft ? 940.0 : 60.0
        let spineShift = analysis.lineY(middle, at: spineX) - analysis.targets[middle]
        let flatShift = analysis.lineY(middle, at: flatX) - analysis.targets[middle]
        #expect(abs(flatShift) <= 2, "平的一侧位移 \(flatShift)")
        #expect(spineShift >= 25, "靠中缝一侧位移 \(spineShift)")
        let output = RGBAImage(try Dewarp().apply(page.curved.makeImage()))
        let residuals = SynthCurvedPage.lineResiduals(output, reference: page.flat, search: 15, tops: page.lineTops)
        #expect(residuals.count == page.lineTops.count, "能测到的行 \(residuals.count) / \(page.lineTops.count)")
        let worst = residuals.max() ?? .infinity
        print(String(format: "[dewarp] 密排 中缝%@：平侧位移 %.2f，中缝侧 %.2f，%d 行，最大残差 %.2f px", spineOnLeft ? "在左" : "在右", flatShift, spineShift, residuals.count, worst))
        #expect(worst <= 2, "最大残差 \(worst)")
    }

    @Test("位移场每一列都单调（首末行外的渐变不会让内容翻转重复）", arguments: [false, true])
    func displacementIsMonotonic(_ spineOnLeft: Bool) throws {
        let page = SynthCurvedPage(amplitude: 0.05, pitch: 34, spineOnLeft: spineOnLeft)
        let analysis = try #require(Dewarp().analyze(page.curved.makeImage()))
        var column = [Float](repeating: 0, count: SynthCurvedPage.height)
        var worst = Float.infinity
        for x in stride(from: 0, to: SynthCurvedPage.width, by: 8) {
            let shifts = (0..<analysis.lineCount).map { analysis.lineY($0, at: Double(x) + 0.5) - analysis.targets[$0] }
            Dewarp.columnDisplacement(lineShifts: shifts, targets: analysis.targets, pitch: analysis.pitch, into: &column)
            for y in 1..<column.count { worst = min(worst, 1 + column[y] - column[y - 1]) }
        }
        // 输出相邻两行在原图上的间距：1 = 不缩放，≤ 0 = 翻转
        print(String(format: "[dewarp] 位移场 中缝%@：最小斜率 %.3f", spineOnLeft ? "在左" : "在右", worst))
        #expect(worst >= 0.4, "最小斜率 \(worst)")
    }

    /// 总装复核（dewarp-review/tight-margins）：首末行贴着图边时，渐变来不及回到 0，页边的页码被裁掉；
    /// 改成压进留白后不丢但被压扁到认不出。口径（规划伙伴 2026-12-07）：不加高画布，压扁页边内容超过 10% 就整页原样返回。
    /// 弯曲后再在页边画一块蓝色标记（图边和首行 / 末行之间的页码），输出里它必须原样都在。
    @Test("页边很窄、页边有内容：不压平，页码原样保留", arguments: [0.03, -0.03])
    func tightMarginsWithEdgeContentUnchanged(_ amplitude: Double) throws {
        let input = Self.tightPage(amplitude: amplitude, mark: true)
        let before = Self.bluePixels(input)
        let image = input.makeImage()
        #expect(Dewarp().analyze(image) == nil, "应当判为不压平")
        let output = try Dewarp().apply(image)
        let after = Self.bluePixels(RGBAImage(output))
        print(String(format: "[dewarp] 窄页边有页码 弯曲 %+.2f：%@，标记像素 %d → %d", amplitude, output === image ? "原样返回" : "已压平", before, after))
        #expect(output === image)
        #expect(after == before, "页边标记 \(before) → \(after)")
    }

    @Test("页边很窄但留白里没有内容：照常压平，正文不丢行", arguments: [0.03, -0.03])
    func tightMarginsWithoutEdgeContentStillFlatten(_ amplitude: Double) throws {
        // 首行 / 末行离图边约一个行距：留白不够渐变（要压缩），但留白里没有墨迹
        let page = amplitude > 0 ? SynthCurvedPage(amplitude: amplitude, pitch: 34, firstTop: 70)
                                 : SynthCurvedPage(amplitude: amplitude, pitch: 34, lastTop: 1362)
        let image = page.curved.makeImage()
        let analysis = try #require(Dewarp().analyze(image), "留白里没有内容时应当压平")
        let output = RGBAImage(try Dewarp().apply(image))
        let residuals = SynthCurvedPage.lineResiduals(output, reference: page.flat, search: 15, tops: page.lineTops)
        print(String(format: "[dewarp] 窄页边无内容 弯曲 %+.2f：%d 行，最大位移 %.1f，最大残差 %.2f px", amplitude, residuals.count, analysis.maxShift, residuals.max() ?? .infinity))
        #expect(residuals.count == page.lineTops.count, "能测到的行 \(residuals.count) / \(page.lineTops.count)")
        #expect((residuals.max() ?? .infinity) <= 2, "最大残差 \(residuals.max() ?? .infinity)")
    }

    /// 往下弯时首行贴顶（中缝侧被推下约 30 px），往上弯时末行贴底（中缝侧被推上约 50 px）；mark = 弯曲后在页边画蓝色页码块
    static func tightPage(amplitude: Double, mark: Bool) -> RGBAImage {
        let w = SynthCurvedPage.width, h = SynthCurvedPage.height
        let page = amplitude > 0 ? SynthCurvedPage(amplitude: amplitude, pitch: 34, firstTop: 36)
                                 : SynthCurvedPage(amplitude: amplitude, pitch: 34, lastTop: 1396)
        var pixels = page.curved.pixels
        if mark {
            for y in amplitude > 0 ? 3..<11 : (h - 11)..<(h - 3) {
                for x in 860..<940 {
                    let i = (y * w + x) * 4
                    pixels[i] = 22; pixels[i + 1] = 77; pixels[i + 2] = 149
                }
            }
        }
        return RGBAImage(width: w, height: h, pixels: pixels)
    }

    static func bluePixels(_ image: RGBAImage) -> Int {
        stride(from: 0, to: image.pixels.count, by: 4).reduce(0) { count, i in
            count + (Int(image.pixels[i + 2]) - Int(image.pixels[i]) > 60 ? 1 : 0)
        }
    }

    @Test("没有文字行的页（纯图）原样返回")
    func pictureOnlyUnchanged() throws {
        let w = 800, h = 1000
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                pixels[i] = UInt8(60 + x * 150 / w); pixels[i + 1] = UInt8(80 + y * 120 / h); pixels[i + 2] = 90
                if (x - 400) * (x - 400) + (y - 500) * (y - 500) < 200 * 200 { pixels[i] = 20; pixels[i + 1] = 30; pixels[i + 2] = 40 }
            }
        }
        let image = RGBAImage(width: w, height: h, pixels: pixels).makeImage()
        #expect(Dewarp().analyze(image) == nil)
        #expect(try Dewarp().apply(image) === image)
    }

    @Test("相邻行朝相反方向弯（不是一张连续的纸，比如混进了界面按钮行）：不处理")
    func inconsistentLinesUnchanged() throws {
        let image = SynthCurvedPage(alternating: true).curved.makeImage()
        #expect(Dewarp().analyze(image) == nil)
        #expect(try Dewarp().apply(image) === image)
    }

    /// 12 MP 性能：`SCANSEW_PERF_TEST=1 swift test -c release --filter dewarp12MP`
    @Test("12 MP（3024×4032）去弯曲 < 300 ms（release）", arguments: [false, true])
    func dewarp12MP(refinesBookBaselines: Bool) throws {
        guard ProcessInfo.processInfo.environment["SCANSEW_PERF_TEST"] != nil else { return }
        let page = SynthCurvedPage()
        let ctx = CGContext(data: nil, width: 3024, height: 4032, bitsPerComponent: 8, bytesPerRow: 3024 * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(page.curved.makeImage(), in: CGRect(x: 0, y: 0, width: 3024, height: 4032))
        let image = ctx.makeImage()!
        var dewarp = Dewarp()
        dewarp.refinesBookBaselines = refinesBookBaselines
        #expect(dewarp.analyze(image) != nil)
        var best = Double.infinity
        for _ in 0..<3 {
            let start = ContinuousClock.now
            _ = try dewarp.apply(image)
            let elapsed = ContinuousClock.now - start
            best = min(best, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        }
        print("[dewarp] 12 MP \(refinesBookBaselines ? "版心细化" : "基础模型") 最快 \(Int(best * 1000)) ms")
        #expect(best < 0.3)
    }

    @Test("本来就平的文字页：几乎不变")
    func flatPageStaysFlat() throws {
        let page = SynthCurvedPage(amplitude: 0)
        let output = RGBAImage(try Dewarp().apply(page.flat.makeImage()))
        let worst = SynthCurvedPage.lineResiduals(output, reference: page.flat).max() ?? .infinity
        #expect(worst <= 1, "最大残差 \(worst)")
        #expect(Dewarp().analyze(page.flat.makeImage()) == nil, "平直页不应处理")
    }
}

#if os(macOS)
/// 独立于准确率断言。按整页识别，只记录合成样本第二行，比较平台、字体和纠错。
struct DewarpPixelProbeTests {
    @Test("合成页像素与 Vision 纠错对照")
    func comparePixels() async throws {
        let serif = try ReplicaTypeface.make(appearance: .warm, size: SynthCurvedPage.fontSize, bold: false)
        let samples = [SynthCurvedPage(), SynthCurvedPage(referenceFont: serif)]
        for (index, page) in samples.enumerated() {
            let font = CTFontCopyPostScriptName(page.typeface)
            let version = CTFontCopyName(page.typeface, kCTFontVersionNameKey) as String? ?? "unknown"
            let input = page.curved.makeImage()
            let output = RGBAImage(try Dewarp().apply(input))
            print("[pixel] \(font) \(version) Vision=\(RecognizeTextRequest().revision) \(ProcessInfo.processInfo.operatingSystemVersionString)")
            var stages = [("flat", page.flat), ("curved", page.curved), ("flattened", output)]
            if index == 0 {
                // 仅作归因对照，不参与评分。第二行第七字占 x=50+6×24 起的 24 列。
                // 保持压平页其余像素不动，分别换回平页的上半部、下方「木」和整个字。
                for (label, rows) in [("upper", 159..<173), ("lower", 173..<184), ("whole", 159..<184)] {
                    var control = output
                    for y in rows {
                        let start = (y * output.width + 194) * 4
                        let span = start..<(start + 24 * 4)
                        control.pixels[span] = page.flat.pixels[span]
                    }
                    stages.append((label, control))
                }
            }
            for (stage, image) in stages {
                var bytes = image.pixels
                for i in stride(from: 3, to: bytes.count, by: 4) { bytes[i] = 255 }
                let data = Data(bytes)
                let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                print("[pixel] \(font) \(stage) \(hash)")
                // 仅允许已核验的固定合成平页，便于在另一系统重建相同输入。无字体文件或外部夹具。
                if stage == "flat", hash == "e8d928ad3c452c14168c99c6ab2d0e6188ec498957eb3b1ddfcba5a630c88705",
                   ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" {
                    let compressed = try (data as NSData).compressed(using: .lzma) as Data
                    for start in stride(from: 0, to: compressed.count, by: 1536) {
                        let block = compressed[start..<min(start + 1536, compressed.count)]
                        print("[pixel-flat-lzma] \(start) \(block.base64EncodedString())")
                    }
                    if let mapping = Dewarp().mapping(for: input) {
                        print("[pixel-map] \(try JSONEncoder().encode(mapping).base64EncodedString())")
                    }
                }
                let raster = RGBAImage(width: image.width, height: image.height, pixels: bytes).makeImage()
                for correction in [true, false] {
                    var request = RecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.recognitionLanguages = VisionTextRecognizer.defaultLanguages.map { Locale.Language(identifier: $0) }
                    request.usesLanguageCorrection = correction
                    let observations = try await request.perform(on: raster)
                    let y = 1 - CGFloat(page.lineTops[1] - 9) / CGFloat(image.height)
                    let row = observations.min {
                        let a = $0.boundingBox.cgRect.midY
                        let b = $1.boundingBox.cgRect.midY
                        return abs(a - y) < abs(b - y)
                    }
                    let text = row?.topCandidates(1).first?.string ?? "(empty)"
                    print("[pixel-ocr] \(font) \(stage) correction=\(correction) \(text)")
                }
            }
        }
    }
}
#endif
