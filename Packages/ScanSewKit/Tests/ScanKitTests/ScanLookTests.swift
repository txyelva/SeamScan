import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ScanKit

/// M6-1 一键扫描件：合成「拍出来的文字页」（阴影 / 暖光 / 渐变光 / 三者叠加），按 roadmap M6-1 的量化验收检查。
@Suite("一键扫描件（M6-1）")
struct ScanLookTests {
    static let degraded: [SynthPage.Degradation] = [.shadow, .warm, .gradient, .combined]

    func process(_ page: SynthPage, _ mode: ScanLookMode) throws -> RGBAImage {
        RGBAImage(try ScanLook().apply(page.photo.makeImage(), mode: mode))
    }

    @Test("纸面均匀：三种模式处理后纸面亮度标准差 ≤ 4，且不高于处理前", arguments: SynthPage.Degradation.allCases)
    func paperIsUniform(_ degradation: SynthPage.Degradation) throws {
        let page = SynthPage.shared(degradation)
        let before = ScanMetrics.paperStd(page.photo, page)
        for mode in ScanLookMode.allCases {
            let after = ScanMetrics.paperStd(try process(page, mode), page)
            #expect(after <= 4, "\(degradation) \(mode)：\(after)")
            #expect(after <= before, "\(degradation) \(mode)：\(before) → \(after)")
        }
    }

    @Test("阴影里的字和亮处一样黑：对比度达标，阴影一致性 ≥ 0.85", arguments: [SynthPage.Degradation.shadow, .combined])
    func shadowTextContrast(_ degradation: SynthPage.Degradation) throws {
        let page = SynthPage.shared(degradation)
        for mode in ScanLookMode.allCases {
            let out = try process(page, mode)
            let lit = ScanMetrics.textContrast(out, page, region: .lit)
            let shadow = ScanMetrics.textContrast(out, page, region: .shadow)
            let minimum: Double = mode == .blackWhite ? 200 : 120
            #expect(lit >= minimum && shadow >= minimum, "\(degradation) \(mode)：亮处 \(lit) 阴影 \(shadow)")
            #expect(shadow / lit >= 0.85, "\(degradation) \(mode)：阴影一致性 \(shadow / lit)")
        }
    }

    @Test("色偏：彩色模式纸面 ≤ 6，灰度和黑白为 0", arguments: degraded)
    func paperIsNeutral(_ degradation: SynthPage.Degradation) throws {
        let page = SynthPage.shared(degradation)
        #expect(ScanMetrics.paperCast(try process(page, .color), page) <= 6)
        #expect(ScanMetrics.paperCast(try process(page, .grayscale), page) == 0)
        #expect(ScanMetrics.paperCast(try process(page, .blackWhite), page) == 0)
    }

    @Test("彩色模式保留印章颜色：色相偏差 ≤ 12°，饱和度 ≥ 原来的 70%", arguments: SynthPage.Degradation.allCases)
    func stampKeepsColor(_ degradation: SynthPage.Degradation) throws {
        let page = SynthPage.shared(degradation)
        let original = ScanMetrics.stampHueSaturation(page.clean, page)
        let after = ScanMetrics.stampHueSaturation(try process(page, .color), page)
        let hueShift = min(abs(after.hue - original.hue), 360 - abs(after.hue - original.hue))
        #expect(hueShift <= 12, "色相 \(original.hue) → \(after.hue)")
        #expect(after.saturation >= original.saturation * 0.7, "饱和度 \(original.saturation) → \(after.saturation)")
    }

    @Test("黑白：阴影区纸面判黑 ≤ 0.5%，文字笔画保留 ≥ 90%", arguments: [SynthPage.Degradation.shadow, .combined])
    func blackWhiteKeepsShadowText(_ degradation: SynthPage.Degradation) throws {
        let page = SynthPage.shared(degradation)
        let out = try process(page, .blackWhite)
        #expect(ScanMetrics.blackPaperInShadow(out, page) <= 0.005)
        #expect(ScanMetrics.inkRecall(out, page) >= 0.9)
    }

    /// OCR：三种模式都不低于处理前（黑白靠 2×2 超采样保住笔画边缘）。
    @Test("OCR：处理后不变差，叠加样本 ≥ 0.95", arguments: SynthPage.Degradation.allCases)
    func ocrDoesNotDegrade(_ degradation: SynthPage.Degradation) async throws {
        let page = SynthPage.shared(degradation)
        let before = try await ScanMetrics.ocrAccuracy(page.photo.makeImage(), truth: page.truthText)
        for mode in ScanLookMode.allCases {
            let after = try await ScanMetrics.ocrAccuracy(try ScanLook().apply(page.photo.makeImage(), mode: mode), truth: page.truthText)
            #expect(after >= before, "\(degradation) \(mode)：\(before) → \(after)")
            #expect(after >= 0.95, "\(degradation) \(mode)：\(after)")
        }
    }

    /// 总装反例 shadow-a4：阴影里饱和度不高的深色块（深青）曾被当成纸，洗成浅青；旁边的深棕块被带出橙色光晕。
    @Test("阴影里的深色色块不被当成纸洗白", arguments: ScanLookMode.allCases)
    func darkPatchInShadowKept(_ mode: ScanLookMode) throws {
        // 叠加样本：暖光让纸本身带饱和度，深青色块的饱和度落在「纸」的范围内，单靠饱和度排除不掉
        let page = SynthPage.shared(.combined)
        var photo = page.photo
        let blocks: [(x: Range<Int>, color: (Float, Float, Float))] = [
            (560..<680, (70, 100, 100)),   // 深青：饱和度约 0.3，和偏暖的纸差不多
            (690..<790, (110, 50, 40)),    // 深棕
        ]
        let rows = 1270..<1350
        for block in blocks {
            for y in rows {
                for x in block.x {
                    let i = y * page.width + x
                    // 用同一位置纸面的明暗和色偏：纸色 ÷ 白纸原色
                    let paperR = Float(page.photo.pixels[(rows.lowerBound - 30) * page.width * 4 + x * 4]) / 255
                    let paperG = Float(page.photo.pixels[(rows.lowerBound - 30) * page.width * 4 + x * 4 + 1]) / 255
                    let paperB = Float(page.photo.pixels[(rows.lowerBound - 30) * page.width * 4 + x * 4 + 2]) / 255
                    photo.pixels[i * 4] = UInt8(block.color.0 * paperR)
                    photo.pixels[i * 4 + 1] = UInt8(block.color.1 * paperG)
                    photo.pixels[i * 4 + 2] = UInt8(block.color.2 * paperB)
                }
            }
        }
        #expect(page.shadowFactor[1300 * page.width + 600] < 0.5, "色块要在阴影里")
        let out = RGBAImage(try ScanLook().apply(photo.makeImage(), mode: mode))
        for block in blocks {
            var lumas: [Double] = []
            for y in rows.dropFirst(10).dropLast(10) {
                for x in block.x.dropFirst(10).dropLast(10) { lumas.append(out.luma(y * page.width + x)) }
            }
            let median = ScanMetrics.median(lumas)
            #expect(median <= 110, "\(mode) 色块 \(block.color)：亮度中位数 \(median)")
        }
    }

    /// 总装反例 interior-96（build/acceptance/m6/color-review）：落在页内、不碰纸边的软边投影（笔、尺子、手指的影子）
    /// 纸色只是整体变暗，必须当纸去掉；曾被「不碰边缘的深色块」规则当成色块，彩色留灰带、黑白变黑带。
    /// 宽度按总装 1200 px 页宽上的 72 / 96 / 116 / 152 px 等比例换算。
    @Test("页内软边投影（不碰纸边）照常去掉", arguments: [72, 96, 116, 152], ScanLookMode.allCases)
    func interiorCastShadowRemoved(_ width1200: Int, _ mode: ScanLookMode) throws {
        let page = SynthPage.shared(.clean)
        var photo = page.photo
        let bandWidth = width1200 * page.width / 1200
        let x0 = page.width * 52 / 100, y0 = page.height * 28 / 100, y1 = page.height * 80 / 100
        let soft = max(2, 6 * page.width / 1200) * 2
        var inside: [Int] = []
        for y in 0..<page.height {
            for x in 0..<page.width {
                // 圆角矩形 + 软边：到矩形边界的距离在 ±soft 内线性过渡
                let dx = max(x0 - x, x - (x0 + bandWidth), 0), dy = max(y0 - y, y - y1, 0)
                let outside = Float(max(dx, dy))
                let insideDepth = Float(min(x - x0, x0 + bandWidth - x, y - y0, y1 - y))
                let t: Float = outside > 0 ? max(0, 1 - outside / Float(soft)) : min(1, 0.5 + insideDepth / Float(soft))
                guard t > 0 else { continue }
                let i = y * page.width + x
                let light = 1 - 0.58 * t
                for c in 0..<3 { photo.pixels[i * 4 + c] = UInt8((Float(photo.pixels[i * 4 + c]) * light).rounded()) }
                if t >= 1, page.paper[i] { inside.append(i) }
            }
        }
        #expect(inside.count > 500)
        let out = RGBAImage(try ScanLook().apply(photo.makeImage(), mode: mode))
        let lumas = inside.map { out.luma($0) }
        let median = ScanMetrics.median(lumas)
        let blackFraction = Double(lumas.filter { $0 < 128 }.count) / Double(lumas.count)
        #expect(median >= 230, "\(width1200) px \(mode)：影内纸面亮度中位数 \(median)")
        #expect(blackFraction <= 0.01, "\(width1200) px \(mode)：影内纸面判黑 \(blackFraction)")
    }

    /// 总装反例 shadow-blue-16（build/acceptance/m6/color-review/26b3b1a/sweep）：混合光照下页内投影偏冷，
    /// 纸 (250,248,242) → 影 (110,109,126)，色度差约 0.12–0.17，过了 0.12 的门槛被当成色块：彩色留下 108/108/139 的蓝灰带，
    /// 黑白影内全黑。投影有宽的半影、印刷色块是硬边，色度差 < 0.24 且软边时按投影去掉。
    /// 同一页放一块和影子同色、但是硬边的色块：必须仍当色块保留（区分靠边缘，不靠颜色）。
    /// 蓝 126 / 132 对应总装扫描的 shadow-blue-16 / 22（色度差 0.11 / 0.14）。
    /// 已知局限（不在这条规则里）：影子更蓝（B ≥ 140）或明显偏暖时，饱和度超过「纸面饱和度 + 0.15」，一开始就不算纸，
    /// 把所有孤岛都当投影也去不掉，main 上同样如此。
    @Test("混合光照下偏蓝的页内软边投影照常去掉，同色硬边色块保留", arguments: [126, 132], ScanLookMode.allCases)
    func mixedLightInteriorShadowRemoved(_ shadowBlue: Int, _ mode: ScanLookMode) throws {
        let width = 1200, height = 1600
        let paper: [Float] = [250, 248, 242], shadow: [Float] = [110, 109, Float(shadowBlue)]
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var text = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let isText = x >= 100 && x < 1100 && y >= 120 && y < 1500 && (y - 120) % 40 < 5 && (x / 23) % 4 != 3
                text[i] = isText
                for c in 0..<3 { pixels[i * 4 + c] = isText ? 32 : UInt8(paper[c]) }
            }
        }
        // 页内投影：96 px 宽的竖条，边界两侧各 12 px 线性半影（总装样张是半径 6 的高斯软边，过渡共 25–32 px）
        let x0 = 620, x1 = 716, y0 = 390, y1 = 1130, half: Float = 12
        var core: [Int] = []
        for y in (y0 - 20)..<(y1 + 20) {
            for x in (x0 - 20)..<(x1 + 20) {
                // 到矩形边界的有符号距离（里面为负）
                let outside = max(x0 - x, x - x1, y0 - y, y - y1)
                let t = max(0, min(1, 0.5 - Float(outside) / (2 * half)))
                guard t > 0 else { continue }
                let i = y * width + x
                for c in 0..<3 {
                    let gain = 1 - (1 - shadow[c] / paper[c]) * t
                    pixels[i * 4 + c] = UInt8((Float(pixels[i * 4 + c]) * gain).rounded())
                }
                if t >= 1, !text[i], (y - 120) % 40 > 12 { core.append(i) }
            }
        }
        // 和影子同色的硬边色块（不碰纸边、不在阴影里）
        let block = (x: 220..<380, y: 1180..<1300)
        for y in block.y {
            for x in block.x {
                let i = y * width + x
                for c in 0..<3 { pixels[i * 4 + c] = UInt8(shadow[c]) }
            }
        }
        let input = RGBAImage(width: width, height: height, pixels: pixels)
        let out = RGBAImage(try ScanLook().apply(input.makeImage(), mode: mode))
        let lumas = core.map { out.luma($0) }
        let median = ScanMetrics.median(lumas)
        let blackFraction = Double(lumas.filter { $0 < 128 }.count) / Double(lumas.count)
        #expect(median >= 230, "蓝 \(shadowBlue) \(mode)：影内纸面亮度中位数 \(median)")
        #expect(blackFraction <= 0.01, "蓝 \(shadowBlue) \(mode)：影内纸面判黑 \(blackFraction)")
        var blockLumas: [Double] = []
        for y in block.y.dropFirst(15).dropLast(15) {
            for x in block.x.dropFirst(15).dropLast(15) { blockLumas.append(out.luma(y * width + x)) }
        }
        let blockMedian = ScanMetrics.median(blockLumas)
        #expect(blockMedian <= 140, "蓝 \(shadowBlue) \(mode)：同色硬边色块被提亮到 \(blockMedian)")
    }

    @Test("满版彩色照片不被当成纸洗白")
    func fullBleedPhotoIsNotWashedOut() throws {
        let width = 400, height = 300
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                pixels[i] = UInt8(40 + x * 150 / width); pixels[i + 1] = UInt8(90 + y * 100 / height); pixels[i + 2] = 60
            }
        }
        let out = RGBAImage(try ScanLook().apply(RGBAImage(width: width, height: height, pixels: pixels).makeImage(), mode: .color))
        var white = 0
        for i in 0..<(width * height) where out.luma(i) > 245 { white += 1 }
        #expect(Double(white) / Double(width * height) < 0.2, "被洗白的比例 \(Double(white) / Double(width * height))")
    }

    /// 总装反例（录屏封面 recorded-book/inputs/01-review-01-cover）：满版深蓝底、低饱和，浅色块和白字只占一小块。
    /// 深蓝不暗于最亮处的 15%、饱和度也低，旧判定把它当成「阴影里的纸」除成白色（≥245 的像素 0% → 55%）。
    @Test("满版深色封面（低饱和深蓝底 + 浅色块）不被当成纸洗白", arguments: ScanLookMode.allCases)
    func fullBleedCoverIsNotWashedOut(_ mode: ScanLookMode) throws {
        let width = 600, height = 800
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        func fill(_ rect: (Int, Int, Int, Int), _ color: (UInt8, UInt8, UInt8)) {
            for y in rect.1..<(rect.1 + rect.3) {
                for x in rect.0..<(rect.0 + rect.2) {
                    let i = (y * width + x) * 4
                    pixels[i] = color.0; pixels[i + 1] = color.1; pixels[i + 2] = color.2
                }
            }
        }
        fill((0, 0, width, height), (42, 44, 54))
        // 上部浅色插画区（约 15%）、几块彩色色块、白色标题字（细横条）
        fill((60, 60, 480, 200), (226, 216, 196))
        for (k, color) in [(178, 62, 52), (44, 118, 128), (206, 178, 66), (120, 92, 150)].enumerated() {
            fill((60 + k * 125, 300, 100, 90), (UInt8(color.0), UInt8(color.1), UInt8(color.2)))
            fill((90 + k * 120, 120, 60, 60), (UInt8(color.0), UInt8(color.1), UInt8(color.2)))
        }
        for line in 0..<4 { fill((80, 460 + line * 50, 440, 6), (245, 245, 245)) }
        for line in 0..<3 { fill((80, 680 + line * 24, 300, 3), (200, 200, 210)) }
        let input = RGBAImage(width: width, height: height, pixels: pixels)
        let out = RGBAImage(try ScanLook().apply(input.makeImage(), mode: mode))
        // 原来是深蓝底的像素里，处理后变亮（> 160）的比例；浅色插画区本来就亮，按白平衡变白是对的，不算
        var background = 0, washed = 0
        for i in 0..<(width * height) where pixels[i * 4] == 42 && pixels[i * 4 + 2] == 54 {
            background += 1
            if out.luma(i) > 160 { washed += 1 }
        }
        let washedFraction = Double(washed) / Double(background)
        let reference = out.luma(770 * width + 560)
        print(String(format: "[scanlook] 满版封面 %@：深蓝底变亮 %.3f，参考点亮度 %.0f → %.0f", "\(mode)", washedFraction, input.luma(770 * width + 560), reference))
        #expect(reference < 128, "深蓝底被洗成 \(reference)")
        #expect(washedFraction < 0.05, "深蓝底变亮的比例 \(washedFraction)")
    }

    /// 用 `SCANSEW_PERF_TEST=1 swift test -c release --filter performance12MP` 运行 12 MP 的 release 性能测试。
    @Test("12 MP（4032×3024）彩色、黑白都 < 300 ms（release）")
    func performance12MP() throws {
        guard ProcessInfo.processInfo.environment["SCANSEW_PERF_TEST"] != nil else { return }
        let page = SynthPage(width: 3024, height: 4032, degradation: .combined, fontSize: 30)
        let image = page.photo.makeImage()
        var best = Double.infinity
        for _ in 0..<3 {
            let start = ContinuousClock.now
            _ = try ScanLook().apply(image, mode: .color)
            let elapsed = ContinuousClock.now - start
            best = min(best, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        }
        print("[scanlook] 12 MP color 最快 \(Int(best * 1000)) ms")
        #expect(best < 0.3)
        var bestBW = Double.infinity
        for _ in 0..<3 {
            let start = ContinuousClock.now
            _ = try ScanLook().apply(image, mode: .blackWhite)
            let elapsed = ContinuousClock.now - start
            bestBW = min(bestBW, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        }
        print("[scanlook] 12 MP 黑白（含 2×2 超采样）最快 \(Int(bestBW * 1000)) ms")
        #expect(bestBW < 0.3)
    }

    /// 人工对比：把目录里的照片处理成三种模式，输出到另一个目录（不入库）。
    @Test("批量处理目录（人工对比用）")
    func processDirectory() throws {
        let env = ProcessInfo.processInfo.environment
        guard let input = env["SCANSEW_SCANLOOK_IN"], let output = env["SCANSEW_SCANLOOK_OUT"] else { return }
        let files = try FileManager.default.contentsOfDirectory(atPath: input).filter { $0.hasSuffix(".jpg") || $0.hasSuffix(".png") }
        for file in files.sorted() {
            let url = URL(fileURLWithPath: input).appending(path: file)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            for mode in ScanLookMode.allCases {
                let out = try ScanLook().apply(image, mode: mode)
                let name = (file as NSString).deletingPathExtension + "-\(mode.rawValue).jpg"
                let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: output).appending(path: name) as CFURL,
                                                           "public.jpeg" as CFString, 1, nil)!
                CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
                CGImageDestinationFinalize(dest)
            }
        }
    }
}
