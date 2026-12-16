import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import ScanKit

@Suite("书页检测：单页 / 双页 + 中缝（合成）")
struct BookPageDetectorTests {
    /// 摊开的书：正面略斜拍，深中缝阴影，白纸，木桌
    static let frontSpread = BookScene(background: .wood, paper: .white, pages: [.text, .text], gutterShadow: 0.45,
                                       corners: [CGPoint(x: 90, y: 330), CGPoint(x: 1120, y: 300),
                                                 CGPoint(x: 1150, y: 1080), CGPoint(x: 60, y: 1110)], seed: 3)
    /// 米黄纸、浅中缝、蓝色格纹布，明显斜拍（透视）
    static let skewedCream = BookScene(background: .fabric, paper: .cream, pages: [.text, .text], gutterShadow: 0.16,
                                       corners: [CGPoint(x: 200, y: 360), CGPoint(x: 1040, y: 280),
                                                 CGPoint(x: 1150, y: 1180), CGPoint(x: 70, y: 1090)], seed: 5)
    /// 左页全出血雪山插画 + 右页文字，深色桌面（真实录屏 t36 的情形）
    static let mountainSpread = BookScene(background: .darkDesk, paper: .white, pages: [.mountain, .text], gutterShadow: 0.25,
                                          corners: [CGPoint(x: 110, y: 380), CGPoint(x: 1110, y: 340),
                                                    CGPoint(x: 1140, y: 1120), CGPoint(x: 80, y: 1150)], seed: 7)

    static func spreadCases() -> [(String, BookScene)] {
        [("正面深中缝", frontSpread), ("斜拍米黄浅中缝", skewedCream), ("全出血雪山插画", mountainSpread)]
    }

    @Test("双页模式：外框和中缝都找准（深 / 浅中缝、米黄纸、斜拍、全出血插画）", arguments: spreadCases())
    func spread(_ named: (String, BookScene)) throws {
        let rendered = named.1.render()
        let result = BookPageDetector().detect(rendered.image, mode: .bookSpread)
        let error = QuadMetrics.error(result.quad, rendered.outer, size: rendered.size)
        let gutter = try #require(result.gutter, "\(named.0)：没有中缝")
        let gutterError = QuadMetrics.gutterError(gutter, try #require(rendered.gutter), size: rendered.size)
        print("[synth] \(named.0) spread error=\(String(format: "%.3f", error)) gutter=\(String(format: "%.3f", gutterError)) conf=\(String(format: "%.2f", result.confidence))/\(String(format: "%.2f", result.gutterConfidence))")
        #expect(result.status == .found)
        #expect(error <= 0.025, "\(named.0) 外框误差 \(error)")
        #expect(gutterError <= 0.02, "\(named.0) 中缝误差 \(gutterError)")
        #expect(result.pageQuads.count == 2)
        #expect(result.pageQuads.allSatisfy { $0.isValid })
    }

    @Test("单页模式：摊开的书里以中缝为一条页边框住一页，不跨过中缝", arguments: spreadCases())
    func singlePageOfSpread(_ named: (String, BookScene)) throws {
        let rendered = named.1.render()
        let result = BookPageDetector().detect(rendered.image, mode: .singlePage)
        let left = QuadMetrics.error(result.quad, try #require(rendered.leftPage), size: rendered.size)
        let right = QuadMetrics.error(result.quad, try #require(rendered.rightPage), size: rendered.size)
        print("[synth] \(named.0) single left=\(String(format: "%.3f", left)) right=\(String(format: "%.3f", right))")
        #expect(result.status == .found)
        #expect(min(left, right) <= 0.025, "\(named.0) 没有框准任何一页：\(left) / \(right)")
        #expect(result.isBookPage, "\(named.0) 应标记为书页")
        if named.0 == "全出血雪山插画" {
            // 插画页不是纸：应当选右边的文字页，而且不被山脊斜线切歪
            #expect(right <= 0.025)
        }
    }

    @Test("单张 A4：深色木桌、浅色桌面、双栏带竖线排版都框准，不臆造中缝", arguments: [
        BookScene.Background.wood, .lightDesk, .darkDesk,
    ])
    func singleSheet(_ background: BookScene.Background) throws {
        let scene = BookScene(background: background, paper: .white,
                              pages: [background == .lightDesk ? .twoColumnsWithRule : .text], gutterShadow: 0,
                              pageSize: CGSize(width: 840, height: 1188),
                              corners: [CGPoint(x: 230, y: 250), CGPoint(x: 990, y: 300),
                                        CGPoint(x: 1010, y: 1380), CGPoint(x: 170, y: 1340)], seed: 11)
        let rendered = scene.render()
        for mode in ScanCaptureMode.allCases {
            let result = BookPageDetector().detect(rendered.image, mode: mode)
            let error = QuadMetrics.error(result.quad, rendered.outer, size: rendered.size)
            print("[synth] A4 \(background) \(mode) error=\(String(format: "%.3f", error)) gutter=\(result.gutter != nil) conf=\(String(format: "%.2f", result.confidence))")
            #expect(result.status == .found)
            #expect(error <= 0.02, "\(background) \(mode) 误差 \(error)")
            #expect(!result.isBookPage, "\(background) \(mode) 单张纸不应当有中缝")
        }
    }

    @Test("收据（细长）也能框住")
    func receipt() throws {
        let scene = BookScene(background: .darkDesk, paper: .white, pages: [.text], gutterShadow: 0,
                              pageSize: CGSize(width: 400, height: 1200),
                              corners: [CGPoint(x: 420, y: 180), CGPoint(x: 800, y: 200),
                                        CGPoint(x: 780, y: 1420), CGPoint(x: 400, y: 1400)], seed: 13)
        let rendered = scene.render()
        let result = BookPageDetector().detect(rendered.image, mode: .singlePage)
        let error = QuadMetrics.error(result.quad, rendered.outer, size: rendered.size)
        print("[synth] receipt error=\(String(format: "%.3f", error))")
        #expect(result.status == .found)
        #expect(error <= 0.025)
    }

    @Test("浅色桌面和白键盘旁的深色、彩色封面，四条页边可自动拍且没有中缝",
          arguments: [[0.10, 0.10, 0.11], [0.84, 0.17, 0.24], [0.76, 0.68, 0.08]])
    func coverOnLightDesk(_ rgb: [CGFloat]) throws {
        let size = CGSize(width: 480, height: 640)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(data: nil, width: 480, height: 640, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: space,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: 0.84, green: 0.83, blue: 0.81, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 533, width: 310, height: 107))
        ctx.setFillColor(red: 0.63, green: 0.65, blue: 0.66, alpha: 1)
        for row in 0..<3 {
            for col in 0..<9 {
                ctx.fill(CGRect(x: col * 36, y: 550 + row * 31, width: 28, height: 24))
            }
        }
        let cover = DocumentQuad(topLeft: CGPoint(x: 0.15, y: 0.81), topRight: CGPoint(x: 0.79, y: 0.84),
                                 bottomRight: CGPoint(x: 0.87, y: 0.13), bottomLeft: CGPoint(x: 0.11, y: 0.12))
        let points = cover.corners.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        ctx.beginPath()
        ctx.addLines(between: points)
        ctx.closePath()
        ctx.setFillColor(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        ctx.fillPath()
        ctx.setFillColor(red: 0.96, green: 0.41, blue: 0.16, alpha: 1)
        ctx.fill(CGRect(x: 116, y: 145, width: 57, height: 314))
        ctx.fill(CGRect(x: 290, y: 145, width: 48, height: 314))
        let image = try #require(ctx.makeImage())

        for mode in ScanCaptureMode.allCases {
            let result = BookPageDetector.live.detect(image, mode: mode)
            #expect(result.status == .found)
            #expect(result.quad.maximumCornerDistance(to: cover) < 0.035)
            #expect(result.gutter == nil)
            var stabilizer = QuadStabilizer()
            for _ in 0..<10 { #expect(!stabilizer.update(result).readyToCapture) }
            #expect(stabilizer.update(result).readyToCapture)
        }
    }

    @Test("严重失焦的白色书页有完整轮廓，仍不能自动拍")
    func blurredSpreadDoesNotAutoCapture() throws {
        let sharp = Self.frontSpread.render().image
        let input = CIImage(cgImage: sharp)
        let soft = input.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 28])
            .cropped(to: input.extent)
        let blurred = try #require(CIContext().createCGImage(soft, from: soft.extent))
        for mode in ScanCaptureMode.allCases {
            #expect(BookPageDetector.live.detect(sharp, mode: mode).status == .found)
            let result = BookPageDetector.live.detect(blurred, mode: mode)
            #expect(result.status != .found)
            var stabilizer = QuadStabilizer()
            for _ in 0..<20 { #expect(!stabilizer.update(result).readyToCapture) }
        }
    }

    @Test("空桌面：不报告找到页面（不会误触自动拍）", arguments: BookScene.Background.allCases)
    func emptyDesk(_ background: BookScene.Background) throws {
        // 用一个画面外的极小四边形当作「没有纸」
        let scene = BookScene(background: background, pages: [.text], gutterShadow: 0, pageSize: CGSize(width: 20, height: 20),
                              corners: [CGPoint(x: -400, y: -400), CGPoint(x: -390, y: -400),
                                        CGPoint(x: -390, y: -390), CGPoint(x: -400, y: -390)], seed: 17)
        let rendered = scene.render()
        for mode in ScanCaptureMode.allCases {
            let result = BookPageDetector().detect(rendered.image, mode: mode)
            print("[synth] empty \(background) \(mode) status=\(result.status) conf=\(String(format: "%.2f", result.confidence))")
            #expect(result.status != .found, "\(background) \(mode)")
            var stabilizer = QuadStabilizer()
            var ready = false
            for _ in 0..<30 { ready = ready || stabilizer.update(result).readyToCapture }
            #expect(!ready)
        }
    }

    @Test("下采样检测的归一化坐标可直接用于全分辨率原图：实时配置与拍照复核结果一致")
    func liveAndStillAgree() throws {
        let rendered = Self.frontSpread.render()
        let still = BookPageDetector().detect(rendered.image, mode: .bookSpread)
        let live = BookPageDetector.live.detect(rendered.image, mode: .bookSpread)
        #expect(QuadMetrics.error(live.quad, rendered.outer, size: rendered.size) <= 0.03)
        #expect(still.quad.maximumCornerDistance(to: live.quad) <= 0.03)
    }

    @Test("BGRA 像素入口与 CGImage 入口结果一致（相机帧路径）")
    func bgraEntry() throws {
        let rendered = Self.mountainSpread.render()
        let image = rendered.image
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = try #require(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let result = bytes.withUnsafeBytes { raw in
            BookPageDetector.live.detect(bgra: raw.baseAddress!, width: width, height: height, bytesPerRow: width * 4, mode: .bookSpread)
        }
        #expect(result.status == .found)
        #expect(QuadMetrics.error(result.quad, rendered.outer, size: rendered.size) <= 0.03)
        let gutter = try #require(result.gutter)
        let truth = try #require(rendered.gutter)
        #expect(QuadMetrics.gutterError(gutter, truth, size: rendered.size) <= 0.025)
    }

    @Test("中缝拆出的两页拼回外框；中缝贴边时退回整个外框")
    func splitAtGutter() {
        let quad = DocumentQuad(topLeft: CGPoint(x: 0.1, y: 0.9), topRight: CGPoint(x: 0.9, y: 0.9),
                                bottomRight: CGPoint(x: 0.9, y: 0.1), bottomLeft: CGPoint(x: 0.1, y: 0.1))
        let pages = quad.split(at: GutterLine(top: CGPoint(x: 0.5, y: 0.9), bottom: CGPoint(x: 0.52, y: 0.1)))
        #expect(pages.count == 2)
        #expect(abs(pages[0].area + pages[1].area - quad.area) < 1e-9)
        #expect(quad.split(at: GutterLine(top: CGPoint(x: 0.1, y: 0.9), bottom: CGPoint(x: 0.1, y: 0.1))).count == 1)
    }
}

@Suite("取景框时序平滑")
struct QuadStabilizerTests {
    static func detection(_ dx: Double, confidence: Double = 0.9, status: PageDetection.Status = .found) -> PageDetection {
        let q = DocumentQuad(topLeft: CGPoint(x: 0.2 + dx, y: 0.8), topRight: CGPoint(x: 0.8 + dx, y: 0.82),
                             bottomRight: CGPoint(x: 0.8 + dx, y: 0.2), bottomLeft: CGPoint(x: 0.2 + dx, y: 0.18))
        return PageDetection(mode: .singlePage, quad: q, gutter: nil, confidence: confidence, gutterConfidence: 0, status: status)
    }

    @Test("帧间抖动被压小，静止约 10 帧后才允许自动拍")
    func smoothsJitterAndBecomesStable() {
        var stabilizer = QuadStabilizer()
        var outputs: [Double] = []
        var readyAt: Int?
        for i in 0..<30 {
            let jitter = (i % 2 == 0 ? 1.0 : -1.0) * 0.006
            let state = stabilizer.update(Self.detection(jitter))
            outputs.append(Double(state.detection!.quad.topLeft.x))
            if state.readyToCapture, readyAt == nil { readyAt = i }
        }
        let outputJitter = zip(outputs.dropFirst(10), outputs.dropFirst(11)).map { abs($0 - $1) }.max()!
        #expect(outputJitter < 0.012 * 0.7, "平滑后帧间跳动 \(outputJitter)")
        #expect((9...14).contains(readyAt ?? -1), "稳定帧 \(String(describing: readyAt))")
    }

    @Test("单帧离谱结果被丢弃；持续 3 帧的新位置才切换")
    func rejectsOutliers() {
        var stabilizer = QuadStabilizer()
        for _ in 0..<5 { _ = stabilizer.update(Self.detection(0)) }
        let outlier = stabilizer.update(Self.detection(0.15))
        #expect(abs(Double(outlier.detection!.quad.topLeft.x) - 0.2) < 0.01)
        _ = stabilizer.update(Self.detection(0))
        var state = stabilizer.update(Self.detection(0.15))
        state = stabilizer.update(Self.detection(0.15))
        #expect(abs(Double(state.detection!.quad.topLeft.x) - 0.2) < 0.01)
        state = stabilizer.update(Self.detection(0.15))
        #expect(abs(Double(state.detection!.quad.topLeft.x) - 0.35) < 0.01)
    }

    @Test("低置信度不自动拍；拍过后同一页不连拍，移开再回来才重新允许")
    func captureArming() {
        var stabilizer = QuadStabilizer()
        var ready = false
        for _ in 0..<20 { ready = ready || stabilizer.update(Self.detection(0, confidence: 0.4, status: .lowConfidence)).readyToCapture }
        #expect(!ready)
        stabilizer.reset()
        for _ in 0..<12 { ready = stabilizer.update(Self.detection(0)).readyToCapture }
        #expect(ready)
        stabilizer.didCapture()
        for _ in 0..<20 { ready = stabilizer.update(Self.detection(0)).readyToCapture }
        #expect(!ready)
        _ = stabilizer.update(nil); _ = stabilizer.update(nil)
        for _ in 0..<12 { ready = stabilizer.update(Self.detection(0)).readyToCapture }
        #expect(ready)
    }

    @Test("翻动或对焦中的帧打断连续稳定计数，确认静止后才拍")
    func unstableFramesResetProgress() {
        var stabilizer = QuadStabilizer()
        for cycle in 0..<8 {
            let x = cycle.isMultiple(of: 2) ? 0.0 : 0.021
            for _ in 0..<6 { #expect(!stabilizer.update(Self.detection(x)).readyToCapture) }
            let soft = stabilizer.update(Self.detection(x, confidence: 0.56))
            #expect(!soft.readyToCapture)
            #expect(soft.stability == 0)
        }
        for _ in 0..<9 { #expect(!stabilizer.update(Self.detection(0.021)).readyToCapture) }
        #expect(stabilizer.update(Self.detection(0.021)).readyToCapture)
    }

    @Test("短暂遮挡不清空取景框，持续丢失才清空")
    func toleratesBriefLoss() {
        var stabilizer = QuadStabilizer()
        _ = stabilizer.update(Self.detection(0))
        for _ in 0..<3 { #expect(stabilizer.update(nil).detection != nil) }
        for _ in 0..<3 { _ = stabilizer.update(nil) }
        #expect(stabilizer.update(nil).detection == nil)
    }
}
