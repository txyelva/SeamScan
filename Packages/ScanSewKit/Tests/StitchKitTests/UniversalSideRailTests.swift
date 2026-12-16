import CoreGraphics
import Foundation
import SharedKit
import Testing
@testable import StitchKit

@Suite("稀疏与单端侧栏")
struct UniversalSideRailTests {
    enum Layout: CaseIterable {
        case topAndSearch, topOnly, searchOnly
    }

    static let background = CGColor(srgbRed: 242 / 255, green: 242 / 255, blue: 247 / 255, alpha: 1)
    static let width = 480
    static let height = 700
    static let railX = 384
    static let shift = 287

    @Test("浅色圆角卡片：顶部和底部可以各自独立保留，滚动条在任一帧都不参与填充",
          arguments: Layout.allCases, [0, 1])
    func sparseRails(layout: Layout, scrollbarFrame: Int) async throws {
        let clean = Self.screens(layout: layout)
        let screens = Self.screens(layout: layout, scrollbarFrame: scrollbarFrame)
        let source = InMemoryImageSource(screens)
        let pipeline = StitchPipeline()
        let analysis = try await pipeline.analyze(source)
        let rail = try #require(analysis.sideRails.right)
        #expect(analysis.sideRails.left == nil)
        #expect((95...106).contains(rail.width))
        #expect((rail.edgeInset ?? 0) >= 5)
        #expect(analysis.overlaps.map(\.offset) == [Self.shift])
        let plan = try pipeline.plan(analysis)
        #expect(plan.seams.allSatisfy { !$0.isLowConfidence })
        switch layout {
        case .topAndSearch: #expect((235..<608).contains(rail.splitY))
        case .topOnly: #expect(rail.splitY == Self.height)
        case .searchOnly: #expect(rail.splitY == 0)
        }

        let image = try pipeline.renderer.render(plan, source: source)
        let height = Self.height + Self.shift
        #expect(image.height == height)
        let expected = SyntheticScreenshots.drawImage(width: Self.width - Self.railX, height: height) { context in
            context.setFillColor(Self.background)
            context.fill(CGRect(x: 0, y: 0, width: Self.width - Self.railX, height: height))
            for (index, rows, y) in [(0, 0..<235, 0), (1, 608..<Self.height, Self.shift + 608)] {
                let piece = clean[index].cropping(to: CGRect(x: Self.railX, y: rows.lowerBound,
                                                            width: Self.width - Self.railX, height: rows.count))!
                SyntheticScreenshots.draw(piece, in: context, y: y, canvasHeight: height)
            }
        }
        let actual = try #require(image.cropping(to: CGRect(x: Self.railX, y: 0, width: expected.width, height: height)))
        #expect(PixelCompare.firstDifference(expected, actual) == nil)
    }

    @Test("滚动停止后才出现的滚动条也从单份侧栏剔除，旧侧栏 JSON 可继续使用")
    func scrollbarInDuplicateFrame() throws {
        let clean = Self.screens(layout: .topAndSearch)
        let scrollbar = Self.screens(layout: .topAndSearch, scrollbarFrame: 1)[1]
        let rails = SideRailDetector().detect(in: try (clean + [scrollbar]).map { try LumaPlane($0) })
        let rail = try #require(rails.right)
        #expect((rail.edgeInset ?? 0) >= 5)
        #expect(try JSONDecoder().decode(SideRail.self, from: JSONEncoder().encode(rail)) == rail)

        let legacy = Data(#"{"width":96,"splitY":419,"fillRow":419}"#.utf8)
        #expect(try JSONDecoder().decode(SideRail.self, from: legacy) == SideRail(width: 96, splitY: 419, fillRow: 419))
    }

    @Test("深浅 iPad 左栏，带分隔线与位于左缘的滚动条", arguments: [false, true])
    func leftRail(dark: Bool) async throws {
        let fixture = SyntheticRailScreenshots.make(side: .left, dark: dark, railWidth: 100)
        let images = fixture.screenshots.enumerated().map { index, image in
            SyntheticScreenshots.drawImage(width: image.width, height: image.height) { ctx in
                SyntheticScreenshots.draw(image, in: ctx, y: 0, canvasHeight: image.height)
                ctx.setFillColor(gray: 0.55, alpha: 1)
                ctx.fill(CGRect(x: 96, y: 0, width: 1, height: image.height))
                if index == 1 { ctx.fill(CGRect(x: 2, y: 120, width: 2, height: 240)) }
            }
        }
        let analysis = try await StitchPipeline().analyze(InMemoryImageSource(images))
        let rail = try #require(analysis.sideRails.left)
        #expect(analysis.sideRails.right == nil)
        #expect((100...108).contains(rail.width))
        #expect((rail.edgeInset ?? 0) >= 4)
        #expect(analysis.overlaps.map(\.offset) == fixture.base.offsets)
        #expect(analysis.overlaps.allSatisfy { $0.confidence >= StitchOptions().lowConfidenceThreshold })
    }

    @Test("普通竖屏：滚动条、圆角卡片留白、字母索引与固定顶底栏均不能触发侧栏",
          arguments: Array(0..<8))
    func ordinaryPortrait(variant: Int) throws {
        let index = variant & 1 != 0, scrollbar = variant & 2 != 0, dark = variant & 4 != 0
        let images = Self.screens(layout: nil, scrollbarFrame: scrollbar ? 1 : nil, letterIndex: index, dark: dark)
        #expect(SideRailDetector().detect(in: try images.map { try LumaPlane($0) }) == .none)
    }

    /// 一张连续的浅色页面，让每一屏在 287 px 的已知位移处复用同一批圆角卡片。
    static func screens(layout: Layout?, scrollbarFrame: Int? = nil, letterIndex: Bool = false,
                        dark: Bool = false) -> [CGImage] {
        let bg = dark ? CGColor(gray: 0.12, alpha: 1) : background
        let card = CGColor(gray: dark ? 0.28 : 1, alpha: 1)
        let ink = CGColor(gray: dark ? 0.95 : 0.14, alpha: 1)
        let pageHeight = height + shift
        let page = SyntheticScreenshots.drawImage(width: width, height: pageHeight) { ctx in
            ctx.setFillColor(bg)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: pageHeight))
            var y = 12
            for row in 0..<15 {
                let h = 48 + (row * 17 % 27)
                let rect = CGRect(x: 16, y: y, width: railX - 16, height: h)
                let cg = SyntheticScreenshots.flipped(rect, canvasHeight: pageHeight)
                ctx.setFillColor(card)
                ctx.addPath(CGPath(roundedRect: cg, cornerWidth: 18, cornerHeight: 18, transform: nil))
                ctx.fillPath()
                ctx.setFillColor(ink)
                for (x, length, dy) in [(31, 18, 15), (69, 54 + row * 17 % 142, 13), (72, 47 + row * 19 % 103, 29),
                                         (303, 20 + row * 9 % 27, 23)] {
                    ctx.fill(SyntheticScreenshots.flipped(CGRect(x: x, y: y + dy, width: length, height: 8),
                                                          canvasHeight: pageHeight))
                }
                y += h + 12 + row * 11 % 15
            }
        }
        return [0, shift].enumerated().map { index, start in
            SyntheticScreenshots.drawImage(width: width, height: height) { ctx in
                let slice = page.cropping(to: CGRect(x: 0, y: start, width: width, height: height))!
                SyntheticScreenshots.draw(slice, in: ctx, y: 0, canvasHeight: height)
                func fill(_ rect: CGRect, color: CGColor = ink) {
                    ctx.setFillColor(color)
                    ctx.fill(SyntheticScreenshots.flipped(rect, canvasHeight: height))
                }
                func circle(y: Int, diameter: Int, color: CGColor) {
                    ctx.setFillColor(color)
                    let rect = CGRect(x: (width + railX - diameter) / 2, y: y, width: diameter, height: diameter)
                    ctx.fillEllipse(in: SyntheticScreenshots.flipped(rect, canvasHeight: height))
                }
                if let layout {
                    if layout != .searchOnly {
                        fill(CGRect(x: 414, y: 28, width: 34, height: 120))
                        circle(y: 173, diameter: 42, color: CGColor(gray: 0.31, alpha: 1))
                        // A change in the top control identifies the source frame in the composite.
                        fill(CGRect(x: 428, y: 187, width: 10, height: 9), color: CGColor(gray: index == 0 ? 1 : 0, alpha: 1))
                    }
                    if layout != .topOnly {
                        circle(y: 622, diameter: 48, color: card)
                        circle(y: 635, diameter: 20, color: ink)
                        circle(y: 639, diameter: 12, color: card)
                        fill(CGRect(x: 438, y: 649, width: index == 0 ? 5 : 9, height: 5))
                    }
                } else {
                    // Status and tabs can extend into the blank right margin of a normal portrait.
                    for y in [0, height - 36] {
                        fill(CGRect(x: 0, y: y, width: width, height: 36), color: bg)
                        fill(CGRect(x: 420, y: y + 10, width: 35, height: 14))
                    }
                    if letterIndex {
                        for y in stride(from: 85, to: 620, by: 23) {
                            fill(CGRect(x: 457, y: y, width: 2, height: 10))
                            fill(CGRect(x: 461, y: y, width: 2, height: 10))
                            fill(CGRect(x: 457, y: y + 4, width: 6, height: 2))
                        }
                    }
                }
                if index == scrollbarFrame {
                    fill(CGRect(x: width - 5, y: 288, width: 3, height: 318),
                         color: CGColor(gray: 0.55, alpha: 1))
                }
            }
        }
    }
}
