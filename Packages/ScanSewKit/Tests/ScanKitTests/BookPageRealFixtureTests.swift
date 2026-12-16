import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ScanKit

/// 用户 2026-12-07 用 iPhone 13 Pro Max 扫描摊开纸质书的录屏截帧（本机 `build/user-fixtures/book-scan-20261207/`，不入库）。
/// 目录不存在时整组跳过；存在时必跑并断言精度。
///
/// 截帧 1284×2778，上下是系统相机界面。测试先裁掉界面，再用人工标注的真值比对（坐标是裁剪后的像素，原点左上）。
/// 注意：t18–t51 四帧上叠着系统相机半透明的蓝色识别框（会多出一圈很直的假边），真实取景时没有这层；
/// t66 / t81 是 App 审片页、详情页的截图（不是相机帧），只用来检查「深色界面上的平整页」不退化。
enum BookFixtures {
    struct Frame: Sendable {
        var name: String
        /// 裁剪区域（原截帧像素，原点左上）
        var crop: CGRect
        /// 单页模式应当框住的那一页
        var single: [CGPoint]
        /// 双页模式外框（右页超出画面的帧没有标注）
        var spread: [CGPoint]?
        var gutter: (top: CGPoint, bottom: CGPoint)?
    }

    static let cameraCrop = CGRect(x: 0, y: 300, width: 1284, height: 1830)

    static let frames: [Frame] = [
        Frame(name: "book-t18s", crop: cameraCrop,
              single: [p(215, 140), p(1203, 118), p(1244, 1798), p(75, 1717)], spread: nil,
              gutter: (p(1203, 118), p(1244, 1798))),
        Frame(name: "book-t22s", crop: cameraCrop,
              single: [p(246, 372), p(1094, 378), p(1080, 1805), p(122, 1712)], spread: nil,
              gutter: (p(1094, 378), p(1080, 1805))),
        Frame(name: "book-t36s", crop: cameraCrop,
              single: [p(452, 128), p(1146, 96), p(1280, 1722), p(493, 1747)],
              spread: [p(110, 155), p(1146, 96), p(1280, 1722), p(83, 1756)],
              gutter: (p(452, 128), p(493, 1747))),
        Frame(name: "book-t51s", crop: cameraCrop,
              single: [p(656, 340), p(1284, 247), p(1284, 1769), p(667, 1727)],
              spread: [p(322, 393), p(1284, 247), p(1284, 1769), p(288, 1686)],
              gutter: (p(656, 340), p(667, 1727))),
        Frame(name: "book-t66s", crop: CGRect(x: 0, y: 560, width: 1284, height: 1740),
              single: [p(55, 28), p(1205, 28), p(1205, 1715), p(55, 1715)], spread: nil, gutter: nil),
        Frame(name: "book-t81s", crop: CGRect(x: 0, y: 800, width: 1284, height: 1400),
              single: [p(52, 148), p(1236, 148), p(1236, 1250), p(52, 1250)], spread: nil, gutter: nil),
    ]

    static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    /// 夹具目录：环境变量 `SCANSEW_BOOK_FIXTURES`，否则从源码目录向上找 `build/user-fixtures/book-scan-20261207`
    /// （worktree 在主仓库下面，也能找到主仓库的 build 目录）。
    static let directory: URL? = {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["SCANSEW_BOOK_FIXTURES"], fm.fileExists(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<10 {
            let candidate = dir.appending(path: "build/user-fixtures/book-scan-20261207")
            if fm.fileExists(atPath: candidate.appending(path: "book-t18s.png").path) { return candidate }
            dir.deleteLastPathComponent()
        }
        return nil
    }()

    static var available: Bool { directory != nil }

    static func image(_ frame: Frame) throws -> CGImage {
        let url = try #require(directory).appending(path: "\(frame.name).png")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let full = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try #require(full.cropping(to: frame.crop))
    }

    /// 像素（原点左上）→ DocumentQuad 归一化坐标（原点左下）
    static func normalized(_ points: [CGPoint], in size: CGSize) -> DocumentQuad {
        DocumentQuad(corners: points.map { CGPoint(x: $0.x / size.width, y: 1 - $0.y / size.height) })
    }

    /// 对应角最大误差，按画面对角线归一化
    static func cornerError(_ quad: DocumentQuad, _ truth: [CGPoint], size: CGSize) -> Double {
        let diag = hypot(Double(size.width), Double(size.height))
        return zip(quad.corners, truth).map { q, t in
            hypot(Double(q.x * size.width - t.x), Double((1 - q.y) * size.height - t.y)) / diag
        }.max() ?? 1
    }

    /// 中缝上下两端横向误差的较大者，按画面宽度归一化
    static func gutterError(_ line: GutterLine, _ truth: (top: CGPoint, bottom: CGPoint), size: CGSize) -> Double {
        max(abs(Double(line.top.x * size.width - truth.top.x)), abs(Double(line.bottom.x * size.width - truth.bottom.x)))
            / Double(size.width)
    }
}

@Suite("真实书页回归（本机样本）", .enabled(if: BookFixtures.available, "没有本机样本目录 build/user-fixtures/book-scan-20261207"))
struct BookPageRealFixtureTests {
    @Test("单页模式：4 帧相机画面都框住正确的那一页（中缝当页边），App 截图里的平整页不退化")
    func singlePage() throws {
        let detector = BookPageDetector()
        for frame in BookFixtures.frames {
            let image = try BookFixtures.image(frame)
            let size = CGSize(width: image.width, height: image.height)
            let result = detector.detect(image, mode: .singlePage)
            let error = BookFixtures.cornerError(result.quad, frame.single, size: size)
            print("[book] \(frame.name) single error=\(String(format: "%.3f", error)) conf=\(String(format: "%.2f", result.confidence)) gutterConf=\(String(format: "%.2f", result.gutterConfidence)) status=\(result.status)")
            #expect(result.status == .found, "\(frame.name)")
            // 门槛：最大角误差 ≤ 对角线 4%（1284×1830 上约 89 px）
            #expect(error <= 0.04, "\(frame.name) 单页角误差 \(error)")
        }
    }

    @Test("单页模式：摊开的书里那一页以中缝为界，标记为书页（会压平）")
    func singlePageUsesGutter() throws {
        let detector = BookPageDetector()
        for frame in BookFixtures.frames.prefix(4) {
            let image = try BookFixtures.image(frame)
            let size = CGSize(width: image.width, height: image.height)
            let result = detector.detect(image, mode: .singlePage)
            let gutter = try #require(result.gutter, "\(frame.name) 没有标出中缝")
            let truth = try #require(frame.gutter)
            let error = BookFixtures.gutterError(gutter, truth, size: size)
            print("[book] \(frame.name) single gutter error=\(String(format: "%.3f", error))")
            #expect(result.isBookPage)
            #expect(error <= 0.05, "\(frame.name) 中缝误差 \(error)")
        }
    }

    @Test("双页模式：插画页 + 文字页的两帧找到整本外框和中缝（中缝不被插画里的山脊、绳子吸走）")
    func bookSpread() throws {
        let detector = BookPageDetector()
        for frame in BookFixtures.frames where frame.spread != nil {
            let image = try BookFixtures.image(frame)
            let size = CGSize(width: image.width, height: image.height)
            let result = detector.detect(image, mode: .bookSpread)
            let error = BookFixtures.cornerError(result.quad, try #require(frame.spread), size: size)
            let gutter = try #require(result.gutter, "\(frame.name) 没有中缝")
            let gutterError = BookFixtures.gutterError(gutter, try #require(frame.gutter), size: size)
            print("[book] \(frame.name) spread error=\(String(format: "%.3f", error)) gutter error=\(String(format: "%.3f", gutterError)) gutterConf=\(String(format: "%.2f", result.gutterConfidence))")
            #expect(result.status == .found)
            #expect(error <= 0.04, "\(frame.name) 外框误差 \(error)")
            #expect(gutterError <= 0.04, "\(frame.name) 中缝误差 \(gutterError)")
            #expect(result.pageQuads.count == 2)
        }
    }

    @Test("双页模式：右页大半在画面外的两帧，中缝仍找对")
    func spreadGutterWithCutOffPage() throws {
        let detector = BookPageDetector()
        for frame in BookFixtures.frames.prefix(2) {
            let image = try BookFixtures.image(frame)
            let size = CGSize(width: image.width, height: image.height)
            let result = detector.detect(image, mode: .bookSpread)
            let gutter = try #require(result.gutter, "\(frame.name) 没有中缝")
            let error = BookFixtures.gutterError(gutter, try #require(frame.gutter), size: size)
            print("[book] \(frame.name) spread(cut) gutter error=\(String(format: "%.3f", error))")
            #expect(error <= 0.05, "\(frame.name) 中缝误差 \(error)")
        }
    }
}
