import CoreGraphics
import Foundation
import SharedKit
import Testing
@testable import ScanKit

@Suite("去弯曲坐标对应：识别压平前的图，文字框换算到压平后（M6-4）")
struct DewarpMappingTests {
    @Test("展平识别框向原图反查，保存来回后仍保留文字和字框")
    func canonicalBoxMappingRoundTrip() throws {
        var dewarp = Dewarp()
        dewarp.refinesBookBaselines = true
        let image = SynthCurvedPage(amplitude: 0.03, spineWidth: 0.08).curved.makeImage()
        let mapping = try #require(dewarp.mapping(for: image))
        let canonical = try #require(PageRecognitionMapping(dewarp: nil, placement: nil,
                                                             inverseDewarp: mapping, canonicalSource: true))
        let decoded = try #require(PageRecognitionMapping.decode(JSONEncoder().encode(canonical)))
        #expect(decoded == canonical)
        let word = CGRect(x: 0.69, y: 0.48, width: 0.04, height: 0.017)
        let normalized = RecognizedText(lines: [.init(text: "的", boundingBox: word, confidence: 1,
                                                     characterBounds: [word])])
        let mapped = decoded.apply(to: normalized)
        let expected = mapping.sourcePoint(forOutputPoint: CGPoint(x: word.midX * Double(image.width),
                                                                    y: (1 - word.midY) * Double(image.height)))
        let actual = try #require(mapped.lines.first)
        #expect(actual.boundingBox.contains(CGPoint(x: expected.x / Double(image.width),
                                                    y: 1 - expected.y / Double(image.height))))
        #expect(actual.text == normalized.plainText)
        #expect(actual.characterBounds == [actual.boundingBox])
    }

    /// 合成弯曲页上第 i 行文字在平直页（真值）和弯曲页上的框（像素，左上角原点）。
    /// 弯曲页的框由平直页的墨迹按生成公式逐点算出（弯曲页上 y_c − dy(x, y_c) = y_f，dy 对 y_c 是线性的，可以直接解）
    static func lineBoxes(_ page: SynthCurvedPage, amplitude: Double, spineWidth: Double) -> [(flat: CGRect, curved: CGRect)] {
        let w = SynthCurvedPage.width, h = SynthCurvedPage.height
        let a = amplitude * Double(h)
        return page.lineTops.compactMap { top in
            var flat = CGRect.null, curved = CGRect.null
            for y in max(0, top - 34)..<min(h, top + 10) {
                for x in 0..<w where page.flat.luma(y * w + x) < 128 {
                    flat = flat.union(CGRect(x: x, y: y, width: 1, height: 1))
                    let u = Double(x) / Double(w)
                    let profile = spineWidth > 0
                        ? (exp((u - 1) / spineWidth) - exp(-1 / spineWidth)) / (1 - exp(-1 / spineWidth))
                        : u * u
                    let k = a * profile
                    // 像素 [y, y+1) 的上下边
                    let y0 = (Double(y) + k * 0.75) / (1 - k * 0.5 / Double(h))
                    let y1 = (Double(y + 1) + k * 0.75) / (1 - k * 0.5 / Double(h))
                    curved = curved.union(CGRect(x: Double(x), y: y0, width: 1, height: y1 - y0))
                }
            }
            return flat.isNull ? nil : (flat, curved)
        }
    }

    @Test("弯曲页的行框换算到压平后，和压平后图上这一行字迹的上下边偏差：最大 ≤ 半个字高（12 px），中位 ≤ 3 px",
          arguments: [(0.03, 0.0), (0.015, 0.0), (0.03, 0.15), (0.05, 0.08), (0.02, 0.05)])
    func mapsLineBoxesOntoFlattenedPage(_ amplitude: Double, _ spineWidth: Double) throws {
        let page = SynthCurvedPage(amplitude: amplitude, spineWidth: spineWidth)
        let mapping = try #require(Dewarp().mapping(for: page.curved.makeImage()))
        // 真值：压平后的图上这一行墨迹的实际范围（行距 80，平直页行框上下各放宽 20 px 不会碰到相邻行）
        let output = RGBAImage(try Dewarp().apply(page.curved.makeImage()))
        let w = output.width
        var errors: [Double] = [], before: [Double] = [], vsFlat: [Double] = []
        for (flat, curved) in Self.lineBoxes(page, amplitude: amplitude, spineWidth: spineWidth) {
            var ink = CGRect.null
            let from = max(0, Int(mapping.outputX(flat.minX).rounded(.down)))
            let to = min(w, Int(mapping.outputX(flat.maxX).rounded(.up)))
            for y in max(0, Int(flat.minY) - 20)..<min(output.height, Int(flat.maxY) + 20) {
                for x in from..<to where output.luma(y * w + x) < 128 {
                    ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            let mapped = mapping.outputRect(forSourceRect: curved)
            errors.append(max(abs(mapped.minY - ink.minY), abs(mapped.maxY - ink.maxY)))
            before.append(max(abs(curved.minY - ink.minY), abs(curved.maxY - ink.maxY)))
            vsFlat.append(max(abs(ink.minY - flat.minY), abs(ink.maxY - flat.maxY)))
            #expect(abs(mapped.minX - ink.minX) <= 3 && abs(mapped.maxX - ink.maxX) <= 3)
        }
        let sorted = errors.sorted()
        print(String(format: "[dewarp-map] 弯曲 %.3f 书脊 %.2f：%d 行，上下边偏差 最大 %.2f 中位 %.2f px（换算前最大 %.1f；压平结果对平直页最大 %.1f）",
                     amplitude, spineWidth, errors.count, sorted.last ?? .infinity, sorted[sorted.count / 2], before.max() ?? 0, vsFlat.max() ?? 0))
        #expect(errors.count == page.lineTops.count)
        // 识别框只有一个外框：逗号往下伸、句号只占下半格，外框的上下边落在哪一列说不准，换算只能按整行的形状估，
        // 误差主要来自字形，几个像素以内；半个字高以内能保证搜索高亮落在这一行上
        #expect((sorted.last ?? .infinity) <= 12, "各行偏差 \(errors.map { String(format: "%.1f", $0) })")
        #expect(sorted[sorted.count / 2] <= 3, "各行偏差 \(errors.map { String(format: "%.1f", $0) })")
    }

    @Test("按已有模型压平和直接压平逐字节相同；尺寸不同时报错")
    func applyWithMappingMatchesApply() throws {
        let image = SynthCurvedPage(amplitude: 0.03, spineWidth: 0.08).curved.makeImage()
        let mapping = try #require(Dewarp().mapping(for: image))
        #expect(mapping.width == image.width && mapping.height == image.height)
        let direct = RGBAImage(try Dewarp().apply(image))
        let viaMapping = RGBAImage(try Dewarp().apply(image, mapping: mapping))
        #expect(direct.pixels == viaMapping.pixels)
        let smaller = try #require(image.cropping(to: CGRect(x: 0, y: 0, width: image.width - 1, height: image.height)))
        #expect(throws: ScanError.processingFailed) { try Dewarp().apply(smaller, mapping: mapping) }
        // 存进文库再读出来（JSON）也一样
        let decoded = try JSONDecoder().decode(DewarpMapping.self, from: JSONEncoder().encode(mapping))
        #expect(decoded == mapping)
    }

    static let sampleText = RecognizedText(lines: [
        .init(text: "卷一　夜航记录 61742", boundingBox: CGRect(x: 0.1, y: 0.9, width: 0.5, height: 0.04), confidence: 0.9),
        .init(text: "请核对页码及页序。", boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.7, height: 0.02), confidence: 0.6),
    ])

    @Test("页边很窄有内容（退回原图）、相邻行反向（低置信度）、本来就平、纯图：没有坐标对应，文字框原样（恒等映射）",
          arguments: ["窄页边往下弯", "窄页边往上弯", "相邻行反向", "本来就平"])
    func noMappingWhenNotFlattened(_ name: String) throws {
        let image: CGImage = switch name {
        case "窄页边往下弯": DewarpTests.tightPage(amplitude: 0.03, mark: true).makeImage()
        case "窄页边往上弯": DewarpTests.tightPage(amplitude: -0.03, mark: true).makeImage()
        case "相邻行反向": SynthCurvedPage(alternating: true).curved.makeImage()
        default: SynthCurvedPage(amplitude: 0).flat.makeImage()
        }
        let mapping = Dewarp().mapping(for: image)
        #expect(mapping == nil, "\(name) 不应压平")
        #expect(Self.sampleText.mapped(by: mapping) == Self.sampleText)
        #expect(try Dewarp().apply(image) === image)
    }

    @Test("换算只改框，不改文字、顺序和置信度")
    func mappingKeepsTextAndOrder() throws {
        let image = SynthCurvedPage(amplitude: 0.03).curved.makeImage()
        let mapping = try #require(Dewarp().mapping(for: image))
        let mapped = Self.sampleText.mapped(by: mapping)
        #expect(mapped.plainText == Self.sampleText.plainText)
        #expect(mapped.lines.map(\.confidence) == Self.sampleText.lines.map(\.confidence))
        for (a, b) in zip(mapped.lines, Self.sampleText.lines) {
            #expect(abs(a.boundingBox.minX - b.boundingBox.minX) < 1e-9 && abs(a.boundingBox.width - b.boundingBox.width) < 1e-9)
            #expect(a.boundingBox.minY >= 0 && a.boundingBox.maxY <= 1)
        }
    }

    @Test("坐标换算是压平的逆：压平后第 y 行取原图 y + d(y)，原图这个位置换算回来就是 y")
    func outputYInvertsDisplacement() throws {
        let image = SynthCurvedPage(amplitude: 0.05, spineWidth: 0.08).curved.makeImage()
        let mapping = try #require(Dewarp().mapping(for: image))
        for x in stride(from: 0.5, to: Double(mapping.width), by: 97) {
            let column = mapping.displacement(atColumn: x)
            for y in stride(from: 0, to: column.count, by: 37) {
                let back = DewarpMapping.outputY(forSourceY: Double(y) + Double(column[y]), column: column)
                #expect(abs(back - Double(y)) < 0.01, "列 \(x) 行 \(y) → \(back)")
            }
        }
    }

    @Test("2D 展开单调，能反解原图 OCR 包络，旧版 JSON 缺少横向字段仍能读取")
    func twoDimensionalMapping() throws {
        let image = SynthCurvedPage(amplitude: 0.05, spineWidth: 0.08).curved.makeImage()
        let mapping = try #require(Dewarp().mapping(for: image))
        #expect(mapping.horizontal != nil)
        let nearSpine = mapping.outputX(860) - mapping.outputX(820)
        let farFromSpine = mapping.outputX(240) - mapping.outputX(200)
        #expect(nearSpine > farFromSpine)
        for x in stride(from: 0.5, to: Double(mapping.width), by: 9.5) {
            for y in stride(from: 0.5, to: Double(mapping.height), by: 51.25) {
                let p = CGPoint(x: x, y: y)
                let source = mapping.sourcePoint(forOutputPoint: p)
                let back = mapping.outputPoint(forSourcePoint: source)
                #expect(hypot(back.x - x, back.y - y) < 0.001)
            }
        }
        let rect = CGRect(x: 140, y: 688, width: 730, height: 26)
        let samples = stride(from: rect.minX, through: rect.maxX, by: 0.5).flatMap { x in
            [rect.minY, rect.maxY].map { mapping.sourcePoint(forOutputPoint: CGPoint(x: x, y: $0)) }
        }
        let source = CGRect(x: samples.map(\.x).min()!, y: samples.map(\.y).min()!,
                            width: samples.map(\.x).max()! - samples.map(\.x).min()!,
                            height: samples.map(\.y).max()! - samples.map(\.y).min()!)
        let output = mapping.outputRect(forSourceRect: source)
        #expect(abs(output.minY - rect.minY) <= 3 && abs(output.maxY - rect.maxY) <= 3)
        #expect(abs(output.minX - rect.minX) <= 3 && abs(output.maxX - rect.maxX) <= 3)
        let data = try JSONEncoder().encode(mapping)
        #expect(try JSONDecoder().decode(DewarpMapping.self, from: data) == mapping)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "horizontal")
        let legacy = try JSONDecoder().decode(DewarpMapping.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(legacy.outputX(860) == 860)
        var vertical = Dewarp()
        vertical.horizontalStrength = 0
        #expect(vertical.mapping(for: image)?.horizontal == nil)
    }

    /// 12 MP 性能：`SCANSEW_PERF_TEST=1 swift test -c release --filter mapping12MP`
    @Test("12 MP（3024×4032）一页 40 行文字框换算 < 50 ms（release）；压平前后识别用图多存一张 JPEG 的耗时一并打印")
    func mapping12MP() throws {
        guard ProcessInfo.processInfo.environment["SCANSEW_PERF_TEST"] != nil else { return }
        let page = SynthCurvedPage()
        let ctx = CGContext(data: nil, width: 3024, height: 4032, bitsPerComponent: 8, bytesPerRow: 3024 * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(page.curved.makeImage(), in: CGRect(x: 0, y: 0, width: 3024, height: 4032))
        let image = ctx.makeImage()!
        let mapping = try #require(Dewarp().mapping(for: image))
        let text = RecognizedText(lines: (0..<40).map { i in
            .init(text: "第 \(i) 行", boundingBox: CGRect(x: 0.05, y: 0.95 - Double(i) * 0.022, width: 0.9, height: 0.018), confidence: 1)
        })
        func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
        var best = Double.infinity
        for _ in 0..<3 {
            let start = ContinuousClock.now
            _ = text.mapped(by: mapping)
            best = min(best, seconds(ContinuousClock.now - start))
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        var jpeg = Double.infinity
        for _ in 0..<3 {
            let start = ContinuousClock.now
            try ImageFile.write(image, to: url, format: .jpeg)
            jpeg = min(jpeg, seconds(ContinuousClock.now - start))
        }
        print("[dewarp-map] 12 MP 换算 40 行最快 \(Int(best * 1000)) ms；多存一张识别用 JPEG 最快 \(Int(jpeg * 1000)) ms")
        #expect(best < 0.05)
    }
}
