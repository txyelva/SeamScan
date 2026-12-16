import CoreGraphics
import Foundation
import Testing
@testable import ScanKit

@Suite("扫描清理边缘（M6-5）")
struct EdgeCleanupTests {
    private let width = 320
    private let height = 400
    private let skin = CGColor(red: 211.0 / 255, green: 156.0 / 255, blue: 125.0 / 255, alpha: 1)
    private let desk = CGColor(red: 122.0 / 255, green: 139.0 / 255, blue: 155.0 / 255, alpha: 1)

    @Test("清理与外边相连的手指和桌面，正文及插图的像素不变")
    func removesSafeObstructions() throws {
        let image = try makePage { context in
            context.setFillColor(desk)
            context.fill(CGRect(x: 0, y: 0, width: 10, height: height))
            context.setFillColor(skin)
            context.fill(CGRect(x: width - 16, y: 160, width: 16, height: 80))
            context.fill(CGRect(x: 82, y: 110, width: 60, height: 42))
            context.setFillColor(gray: 0.10, alpha: 1)
            context.fill(CGRect(x: 61, y: 252, width: 182, height: 4))
        }
        let result = try EdgeCleanup().apply(to: image)
        let paper = try ScanKitTests.pixel(image, x: 160, y: 200)
        #expect(!result.needsRetake)
        #expect(try ScanKitTests.pixel(result.image, x: 5, y: 200) == paper)
        #expect(try ScanKitTests.pixel(result.image, x: 310, y: 200) == paper)
        #expect(try centerPixels(result.image) == centerPixels(image))
    }

    @Test("有笔画穿过肤色区域时保留原页并建议重拍")
    func protectsVisibleInk() throws {
        let image = try makePage { context in
            context.setFillColor(skin)
            context.fill(CGRect(x: 0, y: 165, width: 19, height: 65))
            context.setFillColor(gray: 0.12, alpha: 1)
            context.fill(CGRect(x: 11, y: 196, width: 17, height: 3))
        }
        let result = try EdgeCleanup().apply(to: image)
        #expect(result.needsRetake)
        #expect(result.image === image)
    }

    @Test("手指伸进保护区域时只提示重新拍摄")
    func protectsInwardObstruction() throws {
        let image = try makePage { context in
            context.setFillColor(skin)
            context.fill(CGRect(x: 0, y: 165, width: 38, height: 65))
        }
        let result = try EdgeCleanup().apply(to: image)
        #expect(result.needsRetake)
        #expect(result.image === image)
    }

    @Test("外侧条带有黑色或彩色笔迹时保留该条带", arguments: [false, true])
    func protectsInkAcrossStrip(colored: Bool) throws {
        let image = try makePage { context in
            context.setFillColor(desk)
            context.fill(CGRect(x: 0, y: 0, width: 10, height: height))
            if colored {
                context.setFillColor(red: 0.12, green: 0.16, blue: 0.79, alpha: 1)
            } else {
                context.setFillColor(gray: 0.10, alpha: 1)
            }
            context.fill(CGRect(x: 4, y: 162, width: 3, height: 9))
        }
        let result = try EdgeCleanup().apply(to: image)
        #expect(!result.needsRetake)
        #expect(result.image === image)
    }

    @Test("大片肤色贴边时仍按手指处理，并保留附近的笔画")
    func skinColoredStripStillChecksInk() throws {
        let image = try makePage { context in
            context.setFillColor(skin)
            context.fill(CGRect(x: 0, y: 0, width: 10, height: height))
            context.setFillColor(gray: 0.10, alpha: 1)
            context.fill(CGRect(x: 4, y: 162, width: 11, height: 3))
        }
        let result = try EdgeCleanup().apply(to: image)
        #expect(result.needsRetake)
        #expect(result.image === image)
    }

    @Test("裁边和缩放留下的透明边线不漏掉遮挡")
    func transparentPaddingKeepsObstructionVisible() throws {
        let image = try makePage { context in
            context.setFillColor(skin)
            context.fill(CGRect(x: width - 38, y: 160, width: 38, height: 65))
            context.clear(CGRect(x: width - 1, y: 0, width: 1, height: height))
        }
        let result = try EdgeCleanup().apply(to: image)
        #expect(result.needsRetake)
        #expect(result.image === image)
    }

    /// 审查发现（2026-12-07）：米黄纸、旧书暖黄纸本身落在肤色范围里，没有手指也会从页边漫进正文、判成需要重拍。
    /// 纸面带上下渐暗（台灯光衰减），中间几行正文。
    static let warmPapers: [(Int, Int, Int)] = [(240, 225, 212), (232, 218, 203), (220, 203, 190)]

    @Test("米黄纸、旧书暖黄纸没有手指时不提示重拍、不改图", arguments: warmPapers)
    func warmPaperWithoutFingerIsLeftAlone(_ paper: (Int, Int, Int)) throws {
        let image = try makeWarmPage(paper) { _ in }
        let result = try EdgeCleanup().apply(to: image)
        #expect(!result.needsRetake, "纸色 \(paper) 被当成手指")
        #expect(result.image === image)
    }

    @Test("米黄纸上贴边的手指照常清掉", arguments: warmPapers)
    func warmPaperFingerAtEdgeIsCleaned(_ paper: (Int, Int, Int)) throws {
        let image = try makeWarmPage(paper) { context in
            context.setFillColor(skin)
            context.fill(CGRect(x: width - 16, y: 160, width: 16, height: 80))
        }
        let result = try EdgeCleanup().apply(to: image)
        #expect(!result.needsRetake)
        let cleaned = try ScanKitTests.pixel(result.image, x: width - 8, y: height - 200)
        let paperHere = try ScanKitTests.pixel(image, x: width - 40, y: height - 200)
        #expect(cleaned != (try ScanKitTests.pixel(image, x: width - 8, y: height - 200)), "手指没有被清掉")
        #expect(abs(Int(cleaned[0]) - Int(paperHere[0])) <= 12 && abs(Int(cleaned[2]) - Int(paperHere[2])) <= 12,
                "清掉后应接近纸色：\(cleaned) / \(paperHere)")
        #expect(try centerPixels(result.image) == centerPixels(image))
    }

    @Test("米黄纸上手指伸进正文时仍提示重拍", arguments: warmPapers)
    func warmPaperFingerOverTextNeedsRetake(_ paper: (Int, Int, Int)) throws {
        let image = try makeWarmPage(paper) { context in
            context.setFillColor(skin)
            context.fill(CGRect(x: width - 60, y: 160, width: 60, height: 80))
        }
        let result = try EdgeCleanup().apply(to: image)
        #expect(result.needsRetake)
        #expect(result.image === image)
    }

    /// 12 MP 性能和内存：`SCANSEW_PERF_TEST=1 swift test -c release --filter edgeCleanup12MP`
    @Test("12 MP（3024×4032）米黄纸贴边手指 < 300 ms（release），记录内存峰值增量")
    func edgeCleanup12MP() throws {
        guard ProcessInfo.processInfo.environment["SCANSEW_PERF_TEST"] != nil else { return }
        let w = 3024, h = 4032
        let context = try makeContext(width: w, height: h)
        context.setFillColor(red: 232 / 255, green: 218 / 255, blue: 203 / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.setFillColor(gray: 0.12, alpha: 1)
        for y in stride(from: 600, to: h - 600, by: 90) { context.fill(CGRect(x: 380, y: y, width: w - 760, height: 26)) }
        context.setFillColor(skin)
        context.fill(CGRect(x: w - 200, y: 1600, width: 200, height: 700))
        let image = try #require(context.makeImage())
        var best = Double.infinity
        var before = rusage(), after = rusage()
        getrusage(RUSAGE_SELF, &before)
        for _ in 0..<3 {
            let start = ContinuousClock.now
            let result = try EdgeCleanup().apply(to: image)
            let elapsed = ContinuousClock.now - start
            best = min(best, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
            #expect(!result.needsRetake)
            #expect(result.image !== image, "贴边手指应当被清掉")
        }
        getrusage(RUSAGE_SELF, &after)
        let peakMiB = Double(after.ru_maxrss - before.ru_maxrss) / 1_048_576
        print(String(format: "[edge] 12 MP 最快 %.0f ms，进程内存峰值增量 %.0f MiB", best * 1000, peakMiB))
        #expect(best < 0.3, "12 MP 清理边缘 \(best) s")
    }

    private func makeWarmPage(_ paper: (Int, Int, Int), _ draw: (CGContext) -> Void) throws -> CGImage {
        let context = try makeContext(width: width, height: height)
        let top = CGColor(red: CGFloat(paper.0) / 255, green: CGFloat(paper.1) / 255, blue: CGFloat(paper.2) / 255, alpha: 1)
        let bottom = CGColor(red: CGFloat(paper.0) * 0.9 / 255, green: CGFloat(paper.1) * 0.9 / 255, blue: CGFloat(paper.2) * 0.9 / 255, alpha: 1)
        let gradient = try #require(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1]))
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])
        context.setFillColor(gray: 0.12, alpha: 1)
        for y in stride(from: 80, to: height - 80, by: 24) { context.fill(CGRect(x: 40, y: y, width: width - 80, height: 6)) }
        draw(context)
        return try #require(context.makeImage())
    }

    private func makePage(_ draw: (CGContext) -> Void) throws -> CGImage {
        let context = try makeContext(width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return try #require(context.makeImage())
    }

    private func centerPixels(_ image: CGImage) throws -> Data {
        let region = CGRect(x: 26, y: 33, width: width - 52, height: height - 66)
        let center = try #require(image.cropping(to: region))
        let context = try makeContext(width: center.width, height: center.height)
        context.draw(center, in: CGRect(x: 0, y: 0, width: center.width, height: center.height))
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * context.height)
    }

    private func makeContext(width: Int, height: Int) throws -> CGContext {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
    }
}
