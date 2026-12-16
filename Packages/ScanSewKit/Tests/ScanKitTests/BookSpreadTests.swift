import CoreGraphics
import Foundation
import Testing
@testable import ScanKit

/// 合成跨页：两页文字拼在一起（左页窄一点，中缝不在正中），中缝附近亮度按高斯下降，中缝本身一条窄暗带。
struct SynthSpread {
    let image: RGBAImage
    /// 中缝真实位置
    let gutter: Int
    /// 纸面像素（不含文字、插图、印章）
    let paper: [Bool]

    /// - Parameters:
    ///   - shadowDepth: 中缝处纸面变暗的比例（0.45 = 暗 45%）
    ///   - band: 是否有中缝暗带
    init(shadowDepth: Float = 0.45, band: Bool = true, leftCrop: Int = 40) {
        let page = SynthPage.shared(.clean)
        let leftWidth = page.width - leftCrop
        let width = leftWidth + page.width, height = page.height
        let gutter = leftWidth
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var paper = [Bool](repeating: false, count: width * height)
        let sigma = Float(width) * 0.035
        let bandHalf = Float(width) * 0.004
        var seed: UInt32 = 777
        for y in 0..<height {
            for x in 0..<width {
                let sx = x < gutter ? x + leftCrop : x - gutter
                let s = y * page.width + sx
                let d = Float(x - gutter)
                var light = 1 - shadowDepth * exp(-(d / sigma) * (d / sigma))
                if band, abs(d) < bandHalf { light *= 0.4 }
                seed = seed &* 1_103_515_245 &+ 12345
                let noise = Float(Int(seed >> 29)) - 3.5
                let i = y * width + x
                for c in 0..<3 {
                    let cast: Float = [1.0, 0.93, 0.85][c]
                    let v = Float(page.clean.pixels[s * 4 + c]) * light * cast + noise
                    pixels[i * 4 + c] = UInt8(max(0, min(255, v.rounded())))
                }
                pixels[i * 4 + 3] = 255
                paper[i] = page.paper[s]
            }
        }
        image = RGBAImage(width: width, height: height, pixels: pixels)
        self.gutter = gutter
        self.paper = paper
    }

    /// 处理后的一页：靠中缝一侧（页宽 4%）的纸面平均亮度 − 页中央（页宽 40%–60%）的纸面平均亮度
    func gutterSideDifference(_ output: RGBAImage, crop: CGRect, gutterOnRight: Bool) -> Double {
        let strip = max(2, output.width * 4 / 100)
        let side = gutterOnRight ? (output.width - strip)..<output.width : 0..<strip
        let center = (output.width * 40 / 100)..<(output.width * 60 / 100)
        func meanPaper(_ columns: Range<Int>) -> Double {
            var sum = 0.0, n = 0.0
            for y in 0..<output.height {
                for x in columns where paper[y * image.width + x + Int(crop.minX)] {
                    sum += output.luma(y * output.width + x); n += 1
                }
            }
            return sum / max(1, n)
        }
        return meanPaper(side) - meanPaper(center)
    }
}

@Suite("书籍模式：跨页拆分（M6-3）")
struct BookSpreadTests {
    @Test("找到中缝：误差 ≤ 页宽 1%，置信度够，拆成两页", arguments: [(Float(0.45), true), (0.25, true), (0.45, false), (0.15, false)])
    func findsGutter(_ shadow: Float, _ band: Bool) throws {
        let spread = SynthSpread(shadowDepth: shadow, band: band)
        let detection = try #require(BookSpread().detect(spread.image.makeImage()))
        let pageWidth = Double(min(spread.gutter, spread.image.width - spread.gutter))
        #expect(Double(abs(detection.gutterX - spread.gutter)) <= pageWidth * 0.01,
                "中缝 \(detection.gutterX) ≠ \(spread.gutter)")
        #expect(BookSpread().shouldSplit(detection), "置信度 \(detection.confidence)")
        #expect(BookSpread().split(spread.image.makeImage()).count == 2)
    }

    @Test("拆出的两页去阴影后：中缝侧纸面亮度与页中央的差 ≤ 6", arguments: ScanLookMode.allCases)
    func gutterShadowRemoved(_ mode: ScanLookMode) throws {
        let spread = SynthSpread()
        let source = spread.image.makeImage()
        let detection = try #require(BookSpread().detect(source))
        for (crop, gutterOnRight) in [(detection.left, true), (detection.right, false)] {
            let page = try #require(source.cropping(to: crop))
            let output = RGBAImage(try ScanLook().apply(page, mode: mode))
            let diff = spread.gutterSideDifference(output, crop: crop, gutterOnRight: gutterOnRight)
            #expect(abs(diff) <= 6, "\(mode) \(gutterOnRight ? "左页" : "右页")：\(diff)")
        }
    }

    @Test("单页照片不拆：干净、斜阴影、渐变光、叠加", arguments: SynthPage.Degradation.allCases)
    func singlePageNotSplit(_ degradation: SynthPage.Degradation) {
        let image = SynthPage.shared(degradation).photo.makeImage()
        let detection = BookSpread().detect(image)
        #expect(detection.map { !BookSpread().shouldSplit($0) } ?? true, "置信度 \(detection?.confidence ?? 0)")
        #expect(BookSpread().split(image).count == 1)
    }

    @Test("双栏排版、没有书脊阴影：不拆")
    func flatTwoColumnsNotSplit() {
        let image = SynthSpread(shadowDepth: 0, band: false).image.makeImage()
        #expect(BookSpread().split(image).count == 1)
    }

    @Test("单页一侧有竖直阴影（手或相机挡光）：不拆")
    func oneSidedShadowNotSplit() {
        var page = SynthPage.shared(.clean).clean
        let edge = page.width * 55 / 100
        for y in 0..<page.height {
            for x in 0..<page.width {
                let t = max(0, min(1, Float(x - edge) / 30 + 0.5))
                let light = 1 - 0.45 * t
                for c in 0..<3 {
                    let i = (y * page.width + x) * 4 + c
                    page.pixels[i] = UInt8(Float(page.pixels[i]) * light)
                }
            }
        }
        #expect(BookSpread().split(page.makeImage()).count == 1)
    }

    @Test("手动拆分：单页也拆成两页；不指定中缝时用最佳候选，指定时按指定位置拆")
    func forceSplit() throws {
        let single = SynthPage.shared(.clean).photo.makeImage()
        #expect(BookSpread().split(single).count == 1)
        let pages = BookSpread().forceSplit(single)
        #expect(pages.count == 2)
        #expect(abs(pages[0].width + pages[1].width - single.width) <= single.width / 20, "两页宽 \(pages.map(\.width))")

        let spread = SynthSpread(shadowDepth: 0.08)
        let auto = BookSpread().forcedDetection(spread.image.makeImage())
        #expect(abs(auto.gutterX - spread.gutter) <= spread.image.width / 100, "最佳候选 \(auto.gutterX) ≠ \(spread.gutter)")

        let manual = BookSpread().forcedDetection(spread.image.makeImage(), gutterX: 700)
        #expect(manual.gutterX == 700 && manual.confidence == 0)
        // 手动拆分不裁中缝两侧（用户定的口径）：左页到 700 为止，右页从 700 开始
        #expect(manual.left.maxX == 700 && manual.right.minX == 700, "左 \(manual.left) 右 \(manual.right)")
        let edge = BookSpread().forceSplit(spread.image.makeImage(), gutterX: -5)
        #expect(edge.count == 2, "中缝贴边也不崩")
    }

    @Test("手动拆分不裁中缝：两页宽度加起来等于原图，左右拼回去逐像素就是原图",
          arguments: [nil, -5, 2, 300, 700, 939, 1876, 1878, 5000] as [Int?])
    func manualSplitKeepsEveryPixel(_ gutterX: Int?) throws {
        for image in [SynthSpread(shadowDepth: 0.45).image.makeImage(), SynthPage.shared(.clean).photo.makeImage()] {
            let pages = BookSpread().forceSplit(image, gutterX: gutterX)
            try #require(pages.count == 2)
            #expect(pages[0].width + pages[1].width == image.width, "中缝 \(String(describing: gutterX))：两页宽 \(pages.map(\.width))，原图 \(image.width)")
            #expect(pages.allSatisfy { $0.height == image.height })
            let original = RGBAImage(image), left = RGBAImage(pages[0]), right = RGBAImage(pages[1])
            var joined = [UInt8]()
            joined.reserveCapacity(original.pixels.count)
            for y in 0..<image.height {
                joined += left.pixels[(y * left.width * 4)..<((y + 1) * left.width * 4)]
                joined += right.pixels[(y * right.width * 4)..<((y + 1) * right.width * 4)]
            }
            #expect(joined == original.pixels, "中缝 \(String(describing: gutterX))：拼回去和原图不一样")
        }
    }

    @Test("自动拆页照旧裁掉中缝两侧各 1.5% 页宽，输出逐字节不变", arguments: [(Float(0.45), true), (0.25, true), (0.45, false), (0.15, false)])
    func automaticSplitStillTrimsGutter(_ shadow: Float, _ band: Bool) throws {
        let image = SynthSpread(shadowDepth: shadow, band: band).image.makeImage()
        let detection = try #require(BookSpread().detect(image))
        // 按改动前的公式独立算一遍裁切区域
        let gutter = min(max(detection.gutterX, 2), image.width - 2)
        let trim = min(gutter - 1, image.width - gutter - 1, max(1, Int((Double(min(gutter, image.width - gutter)) * 0.015).rounded())))
        let left = CGRect(x: 0, y: 0, width: gutter - trim, height: image.height)
        let right = CGRect(x: gutter + trim, y: 0, width: image.width - gutter - trim, height: image.height)
        #expect(trim >= 10, "裁边 \(trim) px")
        #expect(detection.left == left && detection.right == right, "左 \(detection.left) 右 \(detection.right)")
        let pages = BookSpread().split(image)
        try #require(pages.count == 2)
        #expect(RGBAImage(pages[0]).pixels == RGBAImage(try #require(image.cropping(to: left))).pixels)
        #expect(RGBAImage(pages[1]).pixels == RGBAImage(try #require(image.cropping(to: right))).pixels)
    }
}
