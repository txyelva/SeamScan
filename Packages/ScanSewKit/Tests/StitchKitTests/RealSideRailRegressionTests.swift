import CoreGraphics
import CoreText
import Foundation
import ImageIO
import SharedKit
import Testing
@testable import StitchKit

/// 用户真机样本（本机 `build/user-fixtures/`，不入库；目录不存在时跳过）。
enum UserFixtures {
    /// 从源码目录向上找 `build/user-fixtures/<name>`（worktree 在主仓库下面，也能找到主仓库的 build 目录）。
    static func directory(_ name: String, probe: String, legacySuffix: String? = nil) -> URL? {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<10 {
            let root = dir.appending(path: "build/user-fixtures")
            let candidate = root.appending(path: name)
            if FileManager.default.fileExists(atPath: candidate.appending(path: probe).path) { return candidate }
            // 兼容原有样本，不将私人目录全名写入源码。
            if let legacySuffix,
               let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil),
               let match = folders.first(where: {
                   $0.lastPathComponent.hasSuffix(legacySuffix) &&
                       FileManager.default.fileExists(atPath: $0.appending(path: probe).path)
               }) { return match }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    /// iPhone Duo 外屏 固定背景应用 首页连续三屏（1374×2000 JPEG，右侧固定侧栏），2026-12-08
    static let duo = directory("duo-outer-rail-20261208", probe: "duo-01.jpg")
    static var duoURLs: [URL] { (1...3).map { duo!.appending(path: "duo-0\($0).jpg") } }
    static let testFlight = directory("duo-testflight-light-20261208", probe: "tf-duo-01.jpg")

    /// iPhone 13 Pro Max 固定背景应用 首页（普通竖屏，悬浮标签栏 + 屏幕固定渐变），2026-12-07
    static let echo = directory("gradient-home", probe: "IMG_8579.PNG", legacySuffix: "-home-13promax-20261207")
    static var echoURLs: [URL] { ["IMG_8579.PNG", "IMG_8580.PNG", "IMG_8581.PNG"].map { echo!.appending(path: $0) } }
}

@Suite("真实 Duo 外屏侧栏（本机样本）", .enabled(if: UserFixtures.duo != nil, "没有本机样本 build/user-fixtures/duo-outer-rail-20261208"))
struct RealDuoSideRailTests {
    static let threshold = StitchOptions().lowConfidenceThreshold
    /// 独立核对（内容列 [0, 1127) 全行逐像素平均差最小处）：646 / 776
    static let truth = [646, 776]

    func crop(_ image: CGImage, _ rect: CGRect) throws -> CGImage { try #require(image.cropping(to: rect)) }

    @Test("检出右侧栏，顶栏与两道重叠准确，0 条橙缝；三种模式渲染完整无错位")
    func duoOuterRail() async throws {
        let source = FileImageSource(UserFixtures.duoURLs)
        let analysis = try await StitchPipeline().analyze(source)
        let rail = try #require(analysis.sideRails.right)
        print("[duo] rails=\(analysis.sideRails) fixed=\(analysis.fixedRegions) overlaps=\(analysis.overlaps)")
        #expect(analysis.sideRails.left == nil)
        #expect((240...255).contains(rail.width), "右侧栏宽 \(rail.width)（约 247：x ≥ 1127）")
        // 分界落在信号环（止于约 700 行）与导航胶囊（始于约 905 行）之间的空隙
        #expect((710...900).contains(rail.splitY), "分界 \(rail.splitY)")
        #expect((395...405).contains(analysis.fixedRegions.top), "顶栏 \(analysis.fixedRegions.top)")
        #expect(analysis.fixedRegions.bottom == 0)
        #expect(analysis.overlaps.map(\.offset) == Self.truth)
        for seam in analysis.overlaps { #expect(seam.confidence >= Self.threshold, "橙缝：\(seam)") }

        let first = try source.image(at: 0), last = try source.image(at: 2)
        let width = first.width, screen = first.height
        let railX = width - rail.width
        var images: [SideRailMode: CGImage] = [:]
        for mode in SideRailMode.allCases {
            let plan = try StitchPlanner.makePlan(analysis, railMode: mode)
            #expect(plan.seams.allSatisfy { !$0.isLowConfidence })
            let image = try CoreGraphicsStitchRenderer().render(plan, source: source)
            // 顶栏 400 + 第一张可滚动 1600 + 646 + 776
            #expect(image.height == 2000 + 646 + 776)
            #expect(image.width == (mode == .cropRail ? railX : width))
            images[mode] = image
            // 超长图渲染器逐像素一致
            let url = FileManager.default.temporaryDirectory.appending(path: "scansew-duo-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: url) }
            try MappedFileStitchRenderer().render(plan, source: source, to: url, format: .png)
            #expect(PixelCompare.firstDifference(try ImageFile.load(url), image) == nil, "\(mode)")
        }
        let single = try #require(images[.singleChrome]), keep = try #require(images[.keepOriginal])
        let cropped = try #require(images[.cropRail])
        let height = single.height
        // 内容列：三种模式完全相同
        let contentRect = CGRect(x: 0, y: 0, width: railX, height: height)
        #expect(PixelCompare.firstDifference(try crop(single, contentRect), cropped) == nil)
        #expect(PixelCompare.firstDifference(try crop(keep, contentRect), cropped) == nil)
        // 单份侧栏：顶部是第一张的灵动岛 + 22:31 + 信号环，底部是最后一张完整的导航胶囊，中间一行一样
        let split = rail.splitY
        #expect(PixelCompare.firstDifference(
            try crop(single, CGRect(x: railX, y: 0, width: rail.width, height: split)),
            try crop(first, CGRect(x: railX, y: 0, width: rail.width, height: split))) == nil)
        #expect(PixelCompare.firstDifference(
            try crop(single, CGRect(x: railX, y: height - (screen - split), width: rail.width, height: screen - split)),
            try crop(last, CGRect(x: railX, y: split, width: rail.width, height: screen - split))) == nil)
        let fillRow = try crop(last, CGRect(x: railX, y: rail.fillRow, width: rail.width, height: 1))
        for y in stride(from: split, to: height - (screen - split), by: 53) {
            #expect(PixelCompare.firstDifference(try crop(single, CGRect(x: railX, y: y, width: rail.width, height: 1)), fillRow) == nil)
        }

        if let output = ProcessInfo.processInfo.environment["SCANSEW_DUO_EXPORT"] {
            try export(images, to: URL(fileURLWithPath: output))
        }
    }

    @Test("对照：关闭侧栏检测（修复前的整行比较）")
    func duoWithoutRailDetection() async throws {
        var options = StitchOptions()
        options.detectSideRails = false
        let analysis = try await StitchPipeline().analyze(FileImageSource(UserFixtures.duoURLs), options: options)
        print("[duo-before] fixed=\(analysis.fixedRegions) overlaps=\(analysis.overlaps)")
        #expect(analysis.sideRails == .none)
    }

    /// 验收材料：三种模式的 PNG + 并排总览 JPG（原样 / 单份侧栏 / 裁去侧栏）。
    func export(_ images: [SideRailMode: CGImage], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let names: [(SideRailMode, String, String)] = [
            (.keepOriginal, "duo-keep-original", "原样"),
            (.singleChrome, "duo-single-chrome", "单份侧栏（默认）"),
            (.cropRail, "duo-crop-rail", "裁去侧栏"),
        ]
        for (mode, name, _) in names {
            try ImageFile.write(try #require(images[mode]), to: directory.appending(path: "\(name).png"), format: .png)
        }
        let scale = 0.5, gap = 60, label = 110
        let columns = names.map { try! #require(images[$0.0]) }
        let width = columns.reduce(gap) { $0 + Int(Double($1.width) * scale) + gap }
        let height = label + Int(Double(columns.map(\.height).max()!) * scale) + gap
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0.93, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        var x = gap
        for ((_, _, title), image) in zip(names, columns) {
            let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
            context.draw(image, in: CGRect(x: x, y: height - label - h, width: w, height: h))
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 44, nil)!
            let text = NSAttributedString(string: "\(title)  \(image.width)×\(image.height)", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
            ])
            context.textPosition = CGPoint(x: x, y: height - label + 34)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            x += w + gap
        }
        try ImageFile.write(try #require(context.makeImage()), to: directory.appending(path: "duo-compare-overview.jpg"), format: .jpeg)
    }
}

@Suite("真实 固定背景应用 竖屏首页不退化（本机样本）", .enabled(if: UserFixtures.echo != nil, "没有本机样本 build/user-fixtures/gradient-home"))
struct RealEchoNoRailRegressionTests {
    @Test("没有侧栏；固定区域 357 / 381，两条拼缝 1207 / 1762 都可信（与侧栏改动前相同）")
    func echoHomeUnchanged() async throws {
        let analysis = try await StitchPipeline().analyze(FileImageSource(UserFixtures.echoURLs))
        #expect(analysis.sideRails == .none)
        #expect(analysis.fixedRegions == FixedRegions(top: 357, bottom: 381))
        #expect(analysis.overlaps.map(\.offset) == [1207, 1762])
        for seam in analysis.overlaps { #expect(seam.confidence >= StitchOptions().lowConfidenceThreshold) }
    }
}

@Suite("真实 TestFlight 浅色侧栏（本机样本）",
       .enabled(if: UserFixtures.testFlight != nil, "没有本机样本 build/user-fixtures/duo-testflight-light-20261208"))
struct RealTestFlightSideRailTests {
    @Test("位移 1064、零橙缝；首尾控件各一份且贯通段没有滚动条；三模式双渲染器同像素")
    func lightRail() async throws {
        let folder = try #require(UserFixtures.testFlight)
        let source = FileImageSource(["tf-duo-01.jpg", "tf-duo-02.jpg"].map { folder.appending(path: $0) })
        let pipeline = StitchPipeline()
        let analysis = try await pipeline.analyze(source)
        let rail = try #require(analysis.sideRails.right)
        #expect(analysis.sideRails.left == nil)
        #expect((245...251).contains(rail.width))
        #expect((920..<1780).contains(rail.splitY))
        #expect((rail.edgeInset ?? 0) >= 19)
        #expect(analysis.fixedRegions == .none)
        #expect(analysis.overlaps.map(\.offset) == [1064])

        let first = try source.image(at: 0), last = try source.image(at: 1)
        let railX = first.width - rail.width
        let cleanRailWidth = rail.width - (rail.edgeInset ?? 0)
        func crop(_ image: CGImage, _ rect: CGRect) throws -> CGImage { try #require(image.cropping(to: rect)) }

        var rendered: [SideRailMode: CGImage] = [:]
        for mode in SideRailMode.allCases {
            let plan = try StitchPlanner.makePlan(analysis, railMode: mode)
            #expect(plan.seams.allSatisfy { !$0.isLowConfidence })
            let image = try pipeline.renderer.render(plan, source: source)
            #expect(image.height == 3064)
            #expect(image.width == (mode == .cropRail ? railX : first.width))
            let url = FileManager.default.temporaryDirectory.appending(path: "scansew-testflight-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: url) }
            try MappedFileStitchRenderer().render(plan, source: source, to: url, format: .png)
            #expect(PixelCompare.firstDifference(image, try ImageFile.load(url)) == nil, "\(mode)")
            rendered[mode] = image
        }
        let single = try #require(rendered[.singleChrome]), keep = try #require(rendered[.keepOriginal])
        let content = CGRect(x: 0, y: 0, width: railX, height: single.height)
        let cropped = try #require(rendered[.cropRail])
        #expect(PixelCompare.firstDifference(try crop(single, content), cropped) == nil)
        #expect(PixelCompare.firstDifference(try crop(keep, content), cropped) == nil)

        let top = CGRect(x: railX, y: 0, width: cleanRailWidth, height: rail.splitY)
        #expect(PixelCompare.firstDifference(try crop(single, top), try crop(first, top)) == nil)
        let bottom = CGRect(x: railX, y: rail.splitY, width: cleanRailWidth, height: last.height - rail.splitY)
        #expect(PixelCompare.firstDifference(try crop(single, bottom.offsetBy(dx: 0, dy: 1064)), try crop(last, bottom)) == nil)

        // JPEG 解码后的原底色用首张无滚动条像素做参照。
        let background = PixelCompare.rgba(try crop(first, CGRect(x: 1300, y: 1300, width: 1, height: 1)))
        let middle = try crop(single, CGRect(x: 1130, y: rail.splitY, width: first.width - 1130, height: 1064))
        let outer = try crop(single, CGRect(x: 1352, y: 0, width: 22, height: single.height))
        for image in [middle, outer] {
            let pixels = PixelCompare.rgba(image)
            #expect(stride(from: 0, to: pixels.count, by: 4).allSatisfy { pixels[$0..<($0 + 4)].elementsEqual(background) })
        }
    }
}
