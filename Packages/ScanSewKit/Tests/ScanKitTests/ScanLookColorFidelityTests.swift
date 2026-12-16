import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ScanKit

@Suite("扫描件彩图保真")
struct ScanLookColorFidelityTests {
    @Test("满版彩色图保留低亮度、饱和度和高光层次")
    func fullBleedKeepsTones() throws {
        // 大片低饱和天空与斑驳岩石都没有白纸可以提供光照参考。
        let input = page(width: 480, height: 384) { x, y in
            if y < 142 {
                let gradient = x * 42 / 480 + y * 24 / 142
                return (70 + gradient, 106 + gradient, 142 + gradient)
            }
            let texture = ((x / 27 + y / 19) % 4) * 26 + x * 12 / 480
            return (103 + texture, 78 + texture, 62 + texture)
        }
        let result = try enhance(input)
        let before = measure(input)
        let after = measure(result)
        #expect(after.nearWhite < 0.02)
        #expect(after.saturation >= before.saturation * 0.8)
        #expect(after.range >= before.range * 0.85)
        #expect(abs(after.median - before.median) < 24)
    }

    @Test("混排图文保留彩图，阴影内纸面和墨迹照常校正，边界两侧无晕环")
    func mixedPageKeepsArtAndCleansPaper() throws {
        let width = 600, height = 480, edge = 294
        let input = page(width: width, height: height) { x, y in
            let light = 0.8 - 0.37 * Double(y) / Double(height)
            if x < edge {
                let texture = (x / 39 + y / 35) % 5 * 15
                let blue = (x / 39 + y / 35) % 3 == 0
                let base = blue ? (74, 106, 132) : (116, 93, 62)
                return (Int(Double(base.0 + texture) * light), Int(Double(base.1 + texture) * light),
                        Int(Double(base.2 + texture) * light))
            }
            let ink = x > 316 && x < 570 && y % 28 < 4 && x % 19 < 12
            let base = ink ? 32.0 : 248.0
            return (Int(base * light), Int(base * light * 0.97), Int(base * light * 0.91))
        }
        let result = try enhance(input)
        let art = CGRect(x: 12, y: 12, width: 260, height: 448)
        let before = measure(input, region: art)
        let after = measure(result, region: art)
        #expect(after.saturation >= before.saturation * 0.78)
        #expect(after.range >= before.range * 0.8)
        #expect(after.nearWhite < 0.01)
        for y in [46, 186, 326, 438] {
            let paper = (edge + 1...edge + 14).map { result.luma(y * width + $0) }
            #expect(paper.allSatisfy { $0 >= 242 }, "纸侧灰带，行 \(y) \(paper)")
            let picture = (edge - 8..<edge - 1).map { result.luma(y * width + $0) }
            #expect(picture.allSatisfy { $0 < 180 }, "图侧白晕，行 \(y) \(picture)")
        }
        #expect(result.luma(421 * width + 343) < 38)
    }

    @Test("白纸和暖旧纸上的深阴影、黑字与红印章", arguments: [false, true])
    func textPageWithStamp(warm: Bool) throws {
        let width = 480, height = 640
        let input = page(width: width, height: height) { x, y in
            let light = x + y / 3 > 345 ? 0.39 : 0.89
            let stamp = (360..<415).contains(x) && (452..<510).contains(y)
                && (x < 365 || x > 410 || y < 457 || y > 505 || x % 11 < 3)
            let ink = (42..<434).contains(x) && (45..<420).contains(y) && y % 26 < 5 && x % 18 < 13
            let base = stamp ? (187, 36, 43) : ink ? (27, 25, 22) : warm ? (250, 222, 183) : (250, 248, 244)
            return (Int(Double(base.0) * light), Int(Double(base.1) * light), Int(Double(base.2) * light))
        }
        let result = try enhance(input)
        #expect(result.luma(401 * width + 402) >= 248)
        #expect(result.luma(391 * width + 402) < 25)
        #expect(result.luma(401 * width + 50) >= 248)
        let i = (480 * width + 362) * 4
        #expect(result.pixels[i] > 135)
        #expect(result.pixels[i + 1] < 65 && result.pixels[i + 2] < 75)
    }

    private static var fixtures: URL? {
        let fm = FileManager.default
        if let input = ProcessInfo.processInfo.environment["SCANSEW_SCANLOOK_BOOK_FIXTURES"] {
            let root = URL(fileURLWithPath: input, isDirectory: true)
            return fm.fileExists(atPath: root.path) ? root : nil
        }
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while dir.path != "/" {
            let root = dir.appending(path: "build/user-fixtures")
            if fm.fileExists(atPath: root.appending(path: "book-scan-20261207").path)
                || fm.fileExists(atPath: root.appending(path: "book-polish-20261208").path) { return root }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    enum BookRegion: String, CaseIterable {
        case mountain, climbing, painting, portrait, pastelCover, shadowText

        // Normalized screen coordinates. These fixtures are captured frames and review
        // screenshots, so use the displayed page interior and avoid the capture UI.
        var fixture: (String, CGRect) {
            switch self {
            case .mountain: ("book-scan-20261207/book-t36s.png", CGRect(x: 0.10, y: 0.161, width: 0.262, height: 0.574))
            case .climbing: ("book-scan-20261207/book-t51s.png", CGRect(x: 0.265, y: 0.252, width: 0.26, height: 0.452))
            case .painting: ("book-polish-20261208/seamscan-review/rev-05-toc-edges.png",
                             CGRect(x: 0.007, y: 0.228, width: 0.367, height: 0.586))
            case .portrait: ("book-polish-20261208/seamscan-review/rev-02-bio-slanted-finger.png",
                             CGRect(x: 0.055, y: 0.241, width: 0.435, height: 0.546))
            case .pastelCover: ("book-polish-20261208/camera-raw/cam-01-cover.png",
                                CGRect(x: 0.188, y: 0.19, width: 0.596, height: 0.41))
            case .shadowText: ("book-polish-20261208/camera-raw/cam-06-text4.png",
                               CGRect(x: 0.22, y: 0.215, width: 0.54, height: 0.398))
            }
        }

        var available: Bool {
            guard let root = ScanLookColorFidelityTests.fixtures else { return false }
            return FileManager.default.fileExists(atPath: root.appending(path: fixture.0).path)
        }
    }

    @Test("离线真书保真：雪山、攀岩、古画、作者照片、浅彩封面和阴影正文",
          .enabled(if: BookRegion.allCases.contains(where: \.available), "外部真书夹具未安装"),
          arguments: BookRegion.allCases.filter(\.available))
    func realBooks(sample: BookRegion) throws {
        let (path, rect) = sample.fixture
        let url = try #require(Self.fixtures).appending(path: path)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let frame = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let crop = CGRect(x: rect.minX * Double(frame.width), y: rect.minY * Double(frame.height),
                          width: rect.width * Double(frame.width), height: rect.height * Double(frame.height))
        let input = RGBAImage(try #require(frame.cropping(to: crop.integral)))
        let result = try enhance(input)
        switch sample {
        case .mountain, .climbing, .pastelCover:
            let before = measure(input), after = measure(result)
            #expect(after.nearWhite <= before.nearWhite + 0.035)
            #expect(after.saturation >= before.saturation * 0.8)
            #expect(after.range >= before.range * 0.85)
        case .painting:
            let art = relativeRegion(input, x: 0.025, y: 0.20, width: 0.21, height: 0.63)
            let paper = relativeRegion(input, x: 0.90, y: 0.22, width: 0.06, height: 0.53)
            #expect(measure(result, region: art).saturation >= measure(input, region: art).saturation * 0.8)
            #expect(abs(measure(result, region: art).median - measure(input, region: art).median) <= 20)
            #expect(measure(result, region: paper).median >= 248)
        case .portrait:
            let art = relativeRegion(input, x: 0.23, y: 0.08, width: 0.25, height: 0.13)
            #expect(measure(result, region: art).saturation >= measure(input, region: art).saturation * 0.8)
            #expect(measure(result, region: art).range >= measure(input, region: art).range * 0.85)
        case .shadowText:
            let paper = relativeRegion(input, x: 0.20, y: 0.87, width: 0.49, height: 0.10)
            let before = measure(input, region: paper), after = measure(result, region: paper)
            #expect(after.median - before.median >= 65)
            #expect(after.median >= 244)
        }
    }

    private func page(width: Int, height: Int, color: (Int, Int) -> (Int, Int, Int)) -> RGBAImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = color(x, y)
                let i = (y * width + x) * 4
                pixels[i] = UInt8(r); pixels[i + 1] = UInt8(g); pixels[i + 2] = UInt8(b)
            }
        }
        return RGBAImage(width: width, height: height, pixels: pixels)
    }

    private func enhance(_ image: RGBAImage) throws -> RGBAImage {
        RGBAImage(try ScanLook().apply(image.makeImage(), mode: .color))
    }

    private func relativeRegion(_ image: RGBAImage, x: Double, y: Double, width: Double, height: Double) -> CGRect {
        CGRect(x: x * Double(image.width), y: y * Double(image.height),
               width: width * Double(image.width), height: height * Double(image.height)).integral
    }

    private func measure(_ image: RGBAImage, region: CGRect? = nil)
        -> (saturation: Double, median: Double, range: Double, nearWhite: Double) {
        let region = region ?? CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var saturation = 0.0, white = 0, samples = 0
        var luma = [Int](repeating: 0, count: 256)
        for y in stride(from: Int(region.minY), to: Int(region.maxY), by: 2) {
            for x in stride(from: Int(region.minX), to: Int(region.maxX), by: 2) {
                let i = y * image.width + x
                let p = i * 4
                let hi = max(image.pixels[p], image.pixels[p + 1], image.pixels[p + 2])
                let lo = min(image.pixels[p], image.pixels[p + 1], image.pixels[p + 2])
                saturation += Double(hi - lo) / Double(max(1, hi))
                let level = Int(image.luma(i))
                luma[level] += 1
                if level >= 245 { white += 1 }
                samples += 1
            }
        }
        func percentile(_ fraction: Double) -> Int {
            var seen = 0
            for (level, frequency) in luma.enumerated() {
                seen += frequency
                if seen > Int(Double(samples - 1) * fraction) { return level }
            }
            return 255
        }
        return (saturation / Double(samples), Double(percentile(0.50)), Double(percentile(0.95) - percentile(0.05)),
                Double(white) / Double(samples))
    }
}
