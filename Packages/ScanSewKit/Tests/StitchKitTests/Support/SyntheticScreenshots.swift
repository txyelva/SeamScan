import CoreGraphics
@testable import StitchKit

/// 生成「已知正确答案」的模拟截图：先画一张很长的页面，再按给定滚动位置截成多屏，
/// 每屏叠加相同的固定顶栏和底栏。用于验证检测器、规划器、渲染器。
struct SyntheticScreenshots {
    let screenshots: [CGImage]
    /// 期望的拼接结果：顶栏 + 页面[0, 最后一屏底部) + 底栏
    let expected: CGImage
    let fixed: FixedRegions
    /// 真实偏移量（像素），`offsets[i]` 对应第 i 与 i+1 张
    let offsets: [Int]

    /// - Parameters:
    ///   - contentStarts: 每屏可滚动区域对应页面的起始行，必须递增
    ///   - blankRowsEvery: 每隔多少行插入一段空白行（模拟段落间距，检测算法要能应付）
    ///   - floatingBarRows: iOS 26 悬浮标签栏（M1-overlay-bar）：压在可滚动区域最下面这么多行上，左右留边、
    ///     半透明（下面的内容透出来，每张都不一样），中间是位置固定的图标。`expected` 里没有这条栏
    ///   - floatingHeaderRows: 顶部滚动边缘效果：可滚动区域最上面这么多行蒙一层半透明白色，每张都不一样
    ///   - screenGradient: 屏幕固定的渐变背景透过内容（固定背景首页）：可滚动区域从上到下蒙一层由 0 渐变到
    ///     这个不透明度的黑色。同一内容滚到不同位置亮度不同，逐像素比较对不上。`expected` 里没有渐变
    ///   - headerVariesPerShot: 动态顶栏（Build 17 什么值得买：搜索框热词每张都变）：顶栏中间的白块每张位置、宽度都不同，
    ///     只有顶栏最上面一段每张相同。`expected` 用第一张的顶栏
    static func make(
        width: Int = 300,
        screenHeight: Int = 600,
        fixed: FixedRegions = FixedRegions(top: 60, bottom: 50),
        contentStarts: [Int] = [0, 300, 550, 950, 1070],
        blankRowsEvery: Int = 0,
        blankRanges: [Range<Int>] = [],
        periodic: (range: Range<Int>, period: Int)? = nil,
        firstHeaderDiffers: Bool = false,
        translucentHeaderRows: Int = 0,
        floatingBarRows: Int = 0,
        floatingHeaderRows: Int = 0,
        screenGradient: Double = 0,
        headerVariesPerShot: Bool = false,
        seed: UInt64 = 42
    ) -> SyntheticScreenshots {
        let scrollHeight = screenHeight - fixed.top - fixed.bottom
        let pageHeight = contentStarts.last! + scrollHeight
        var rng = SplitMix64(seed: seed)

        let rawPage = drawImage(width: width, height: pageHeight) { ctx in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: pageHeight))
            var y = 0
            while y < pageHeight {
                let lineHeight = Int(rng.next() % 18) + 8
                if blankRowsEvery > 0, y % blankRowsEvery < 30 { y += lineHeight; continue }
                var x = 8
                while x < width - 8 {
                    let w = Int(rng.next() % 40) + 6
                    ctx.setFillColor(red: rng.unit(), green: rng.unit(), blue: rng.unit(), alpha: 1)
                    ctx.fill(flipped(CGRect(x: x, y: y, width: min(w, width - 8 - x), height: lineHeight - 3), canvasHeight: pageHeight))
                    x += w + Int(rng.next() % 8) + 2
                }
                y += lineHeight
            }
            // 强制空白的行（段落间距、滚动到底部之后的回弹区域）
            ctx.setFillColor(gray: 1, alpha: 1)
            for range in blankRanges {
                ctx.fill(flipped(CGRect(x: 0, y: range.lowerBound, width: width, height: range.count), canvasHeight: pageHeight))
            }
        }
        // 周期性重复的内容（内容相同的聊天气泡、列表行）
        let page: CGImage
        if let periodic {
            let tile = rawPage.cropping(to: CGRect(x: 0, y: periodic.range.lowerBound, width: width, height: periodic.period))!
            page = drawImage(width: width, height: pageHeight) { ctx in
                draw(rawPage, in: ctx, y: 0, canvasHeight: pageHeight)
                var y = periodic.range.lowerBound
                while y < periodic.range.upperBound {
                    let h = min(periodic.period, periodic.range.upperBound - y)
                    draw(tile.cropping(to: CGRect(x: 0, y: 0, width: width, height: h))!, in: ctx, y: y, canvasHeight: pageHeight)
                    y += h
                }
            }
        } else {
            page = rawPage
        }

        let header = drawImage(width: width, height: max(fixed.top, 1)) { ctx in
            ctx.setFillColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: fixed.top))
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: width / 3, y: fixed.top / 3, width: width / 3, height: fixed.top / 3))
        }
        func dynamicHeader(_ index: Int) -> CGImage {
            drawImage(width: width, height: max(fixed.top, 1)) { ctx in
                ctx.setFillColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: fixed.top))
                ctx.setFillColor(gray: 1, alpha: 1)
                // y 轴向上：白块（搜索框）在顶栏的下 2/3，上 1/3（状态栏）每张相同
                ctx.fill(CGRect(x: width / 6 + (index * 37) % (width / 4), y: fixed.top / 6,
                                width: width / 3 + (index * 23) % (width / 5), height: fixed.top / 3))
            }
        }
        let footer = drawImage(width: width, height: max(fixed.bottom, 1)) { ctx in
            ctx.setFillColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: fixed.bottom))
            for i in 0..<4 {
                ctx.setFillColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1)
                ctx.fill(CGRect(x: 20 + i * width / 4, y: fixed.bottom / 4, width: 24, height: fixed.bottom / 2))
            }
        }

        // 大标题收缩：第一张的导航栏没有居中的小标题，后面几张有
        let firstHeader = drawImage(width: width, height: max(fixed.top, 1)) { ctx in
            ctx.setFillColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: fixed.top))
        }

        let screenshots = contentStarts.enumerated().map { index, start in
            drawImage(width: width, height: screenHeight) { ctx in
                if fixed.top > 0 {
                    draw(headerVariesPerShot ? dynamicHeader(index) : firstHeaderDiffers && index == 0 ? firstHeader : header,
                         in: ctx, y: 0, canvasHeight: screenHeight)
                }
                let slice = page.cropping(to: CGRect(x: 0, y: start, width: width, height: scrollHeight))!
                draw(slice, in: ctx, y: fixed.top, canvasHeight: screenHeight)
                if screenGradient > 0 {
                    for row in 0..<scrollHeight {
                        ctx.setFillColor(gray: 0, alpha: screenGradient * Double(row) / Double(max(scrollHeight - 1, 1)))
                        ctx.fill(flipped(CGRect(x: 0, y: fixed.top + row, width: width, height: 1), canvasHeight: screenHeight))
                    }
                }
                // 半透明导航栏：顶栏最下面几行透出正在滚过的内容，每张都不一样
                if translucentHeaderRows > 0, start >= translucentHeaderRows {
                    let behind = page.cropping(to: CGRect(x: 0, y: start - translucentHeaderRows, width: width, height: translucentHeaderRows))!
                    ctx.setAlpha(0.35)
                    draw(behind, in: ctx, y: fixed.top - translucentHeaderRows, canvasHeight: screenHeight)
                    ctx.setAlpha(1)
                }
                if floatingBarRows > 0 {
                    // 半透明胶囊：内容按 30% 透出；图标不透明、每张位置相同
                    let barY = screenHeight - fixed.bottom - floatingBarRows
                    ctx.setFillColor(red: 0.97, green: 0.97, blue: 0.99, alpha: 0.7)
                    ctx.fill(flipped(CGRect(x: width / 8, y: barY, width: width * 3 / 4, height: floatingBarRows), canvasHeight: screenHeight))
                    for i in 0..<3 {
                        ctx.setFillColor(red: i == 0 ? 0.0 : 0.2, green: i == 0 ? 0.48 : 0.2, blue: i == 0 ? 1.0 : 0.2, alpha: 1)
                        ctx.fill(flipped(CGRect(x: width / 4 + i * width / 4 - 8, y: barY + floatingBarRows / 4,
                                                width: 16, height: floatingBarRows / 2), canvasHeight: screenHeight))
                    }
                }
                if floatingHeaderRows > 0 {
                    ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.6)
                    ctx.fill(flipped(CGRect(x: 0, y: fixed.top, width: width, height: floatingHeaderRows), canvasHeight: screenHeight))
                }
                if fixed.bottom > 0 { draw(footer, in: ctx, y: screenHeight - fixed.bottom, canvasHeight: screenHeight) }
            }
        }

        let expectedHeight = fixed.top + pageHeight + fixed.bottom
        let expected = drawImage(width: width, height: expectedHeight) { ctx in
            if fixed.top > 0 {
                draw(headerVariesPerShot ? dynamicHeader(0) : firstHeaderDiffers ? firstHeader : header, in: ctx, y: 0, canvasHeight: expectedHeight)
            }
            draw(page, in: ctx, y: fixed.top, canvasHeight: expectedHeight)
            if fixed.bottom > 0 { draw(footer, in: ctx, y: expectedHeight - fixed.bottom, canvasHeight: expectedHeight) }
        }

        let offsets = zip(contentStarts.dropFirst(), contentStarts).map { $0 - $1 }
        return SyntheticScreenshots(screenshots: screenshots, expected: expected, fixed: fixed, offsets: offsets)
    }

    var analysis: StitchAnalysis {
        StitchAnalysis(
            imageSizes: screenshots.map { CGSize(width: $0.width, height: $0.height) },
            fixedRegions: fixed,
            overlaps: offsets.map { OverlapResult(offset: $0, confidence: 1) }
        )
    }

    // MARK: 绘图工具（y 轴向下的调用方式，内部翻转）

    static func drawImage(width: Int, height: Int, _ body: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setShouldAntialias(false)
        body(ctx)
        return ctx.makeImage()!
    }

    static func flipped(_ rect: CGRect, canvasHeight: Int) -> CGRect {
        CGRect(x: rect.minX, y: CGFloat(canvasHeight) - rect.maxY, width: rect.width, height: rect.height)
    }

    static func draw(_ image: CGImage, in ctx: CGContext, y: Int, canvasHeight: Int) {
        ctx.draw(image, in: flipped(CGRect(x: 0, y: y, width: image.width, height: image.height), canvasHeight: canvasHeight))
    }
}

/// 可复现的伪随机数（测试结果不随运行变化）。
struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> CGFloat { CGFloat(next() % 1000) / 1000 }
}
