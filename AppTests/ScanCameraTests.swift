import os
import ScanSewAppCore
import ScanKit
import Testing
import UIKit
@testable import ScanSew

/// 测试用相机：检测结果由测试注入，拍照返回一张固定的「完整原图」。
@MainActor
final class FakeScanCameraSource: ScanCameraSource {
    var onDetection: ((PageDetection) -> Void)?
    var mode: ScanCaptureMode = .singlePage
    var startResult: ScanCameraStartResult = .running
    var preview: ScanCameraPreviewContent { .none }
    private(set) var photoRequests = 0
    let photo: Data

    init(photo: Data = CameraFixtures.photoData()) { self.photo = photo }

    func start() async -> ScanCameraStartResult { startResult }
    func stop() {}

    func capturePhoto(flash: ScanFlashMode) async throws -> Data {
        photoRequests += 1
        return photo
    }

    func send(_ detection: PageDetection, times: Int = 1) {
        for _ in 0..<times { onDetection?(detection) }
    }
}

enum CameraFixtures {
    static let photoSize = CGSize(width: 600, height: 800)

    /// 纯色背景上的一块浅色区域：检测器复核不一定找得到，相机会沿用取景框。
    static func photoImage(size: CGSize = photoSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.35, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 0.85, alpha: 1).setFill()
            context.fill(CGRect(x: size.width * 0.15, y: size.height * 0.12, width: size.width * 0.7, height: size.height * 0.76))
        }
    }

    static func photoData(size: CGSize = photoSize) -> Data { photoImage(size: size).pngData()! }

    static let pageQuad = DocumentQuad(topLeft: CGPoint(x: 0.15, y: 0.88), topRight: CGPoint(x: 0.85, y: 0.88),
                                       bottomRight: CGPoint(x: 0.85, y: 0.12), bottomLeft: CGPoint(x: 0.15, y: 0.12))
    static let spreadQuad = DocumentQuad(topLeft: CGPoint(x: 0.05, y: 0.8), topRight: CGPoint(x: 0.95, y: 0.82),
                                         bottomRight: CGPoint(x: 0.96, y: 0.2), bottomLeft: CGPoint(x: 0.04, y: 0.18))
    static let gutter = GutterLine(top: CGPoint(x: 0.5, y: 0.81), bottom: CGPoint(x: 0.5, y: 0.19))

    static func single(_ status: PageDetection.Status = .found, confidence: Double = 0.9) -> PageDetection {
        PageDetection(mode: .singlePage, quad: pageQuad, gutter: nil, confidence: confidence, gutterConfidence: 0, status: status)
    }

    static func spread(gutter: GutterLine? = gutter) -> PageDetection {
        PageDetection(mode: .bookSpread, quad: spreadQuad, gutter: gutter, confidence: 0.9,
                      gutterConfidence: gutter == nil ? 0 : 0.8, status: .found)
    }
}

@MainActor
struct ScanCameraTests {
    @Test("拍摄结果和终止回调竞争时只恢复一次")
    func photoCompletionIsSingleUse() {
        let results = OSAllocatedUnfairLock(initialState: [Bool]())
        let delegate = PhotoDelegate { result in
            results.withLock { $0.append((try? result.get()) != nil) }
        }
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            delegate.finish(.failure(ScanError.processingFailed))
        }
        delegate.finish(.success(Data([1])))
        #expect(results.withLock { $0 } == [false])
        let success = PhotoDelegate { result in
            results.withLock { $0.append((try? result.get()) != nil) }
        }
        success.finish(.success(Data([1])))
        success.finish(.failure(ScanError.processingFailed))
        #expect(results.withLock { $0 } == [false, true])
    }

    @Test("相机停止后迟到的取景回调不会再次触发快门")
    func ignoresLateFrames() async {
        let source = FakeScanCameraSource()
        let model = ScanCameraModel(source: source)
        await model.start()
        model.stop()
        source.send(CameraFixtures.single(), times: 40)
        await Task.yield()
        #expect(model.detection == nil)
        #expect(source.photoRequests == 0)
    }

    @Test("单页取景隐藏中缝线和标签，双页取景仍显示中缝")
    func liveOverlayOnlyShowsGutterInSpreadMode() {
        var page = CameraFixtures.single()
        page.gutter = CameraFixtures.gutter
        page.gutterConfidence = 0.85
        #expect(page.isBookPage)
        #expect(ScanCameraView.visibleGutter(in: page, mode: .singlePage) == nil)
        #expect(ScanCameraView.visibleGutter(in: CameraFixtures.spread(), mode: .singlePage) == nil)
        #expect(ScanCameraView.visibleGutter(in: CameraFixtures.spread(), mode: .bookSpread) == CameraFixtures.gutter)
        #expect(ScanCameraView.visibleGutter(in: CameraFixtures.spread(gutter: nil), mode: .bookSpread) == nil)
    }

    private func waitUntil(_ condition: () -> Bool, seconds: Double = 5) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("切换单页 / 书籍双页：同步给相机、清空旧取景框，旧模式的检测结果被丢弃")
    func modeSwitchResetsDetection() async {
        let source = FakeScanCameraSource()
        let model = ScanCameraModel(source: source, autoCapture: false)
        await model.start()
        #expect(model.phase == .running)
        source.send(CameraFixtures.single(), times: 3)
        #expect(model.detection != nil)

        model.setMode(.bookSpread)
        #expect(source.mode == .bookSpread)
        #expect(model.detection == nil)
        #expect(model.stability == 0)
        // 切换前已经在路上的单页结果不能画到双页模式上
        source.send(CameraFixtures.single(), times: 3)
        #expect(model.detection == nil)
        source.send(CameraFixtures.spread(), times: 2)
        #expect(model.detection?.gutter != nil)
        #expect(model.hint == "已对准两页和中缝")
    }

    @Test("自动快门：稳定可信的页面只拍一张；低置信度、没找到页面、关闭自动时都不拍")
    func autoCaptureGating() async throws {
        let source = FakeScanCameraSource()
        let model = ScanCameraModel(source: source)
        await model.start()
        #expect(model.autoCapture)

        source.send(CameraFixtures.single(.lowConfidence, confidence: 0.45), times: 30)
        source.send(.notFound(.singlePage), times: 10)
        try await Task.sleep(for: .milliseconds(100))
        #expect(source.photoRequests == 0)
        #expect(model.hint.contains("手动拍") || model.hint.contains("对准"))

        source.send(CameraFixtures.single(), times: 30)
        try await waitUntil { model.captures.count == 1 }
        #expect(model.captures.count == 1)
        // 同一页继续静止不连拍
        source.send(CameraFixtures.single(), times: 30)
        try await Task.sleep(for: .milliseconds(100))
        #expect(source.photoRequests == 1)

        model.setAutoCapture(false)
        source.send(.notFound(.singlePage), times: 3)
        source.send(CameraFixtures.single(), times: 30)
        try await Task.sleep(for: .milliseconds(100))
        #expect(source.photoRequests == 1)
    }

    @Test("手动拍照保留完整原图数据和取景框")
    func manualCaptureKeepsFullOriginal() async throws {
        let source = FakeScanCameraSource()
        let model = ScanCameraModel(source: source, autoCapture: false)
        await model.start()
        source.send(CameraFixtures.single(.lowConfidence, confidence: 0.5), times: 3)
        await model.capture()

        let capture = try #require(model.captures.first)
        #expect(capture.photo == source.photo)
        #expect(capture.pixelSize == CameraFixtures.photoSize)
        #expect(capture.loadOriginal().size == CameraFixtures.photoSize)
        #expect(capture.detection.status != .notFound)
        #expect(capture.detection.quad.isValid)
        #expect(capture.thumbnail != nil)

        model.removeLastCapture()
        #expect(model.captures.isEmpty)
    }

    @Test("没有相机权限：显示权限面板，不会拍照")
    func deniedPermission() async {
        let source = FakeScanCameraSource()
        source.startResult = .denied
        let model = ScanCameraModel(source: source)
        await model.start()
        #expect(model.phase == .denied)
        await model.capture()
        #expect(source.photoRequests == 0)
        #expect(model.hint == "需要相机权限")
    }

    @Test("拍照后的复核结果不可信时沿用取景框，都不可信时整张原图")
    func chooseDetection() {
        let live = CameraFixtures.single(.lowConfidence, confidence: 0.5)
        #expect(ScanCameraModel.choose(still: .notFound(.singlePage), live: live, mode: .singlePage) == live)
        let still = CameraFixtures.single()
        #expect(ScanCameraModel.choose(still: still, live: live, mode: .singlePage) == still)
        #expect(ScanCameraModel.choose(still: nil, live: nil, mode: .bookSpread).status == .notFound)
        // 模式不同的取景结果不能用
        #expect(ScanCameraModel.choose(still: nil, live: live, mode: .bookSpread).status == .notFound)
    }
}

@MainActor
struct ScanCaptureReviewTests {
    private func capture(_ detection: PageDetection, mode: ScanCaptureMode) -> ScanCapture {
        ScanCapture(photo: CameraFixtures.photoData(), detection: detection, mode: mode, thumbnail: nil)
    }

    @Test("单页带着检测四角进入审片：默认展平，裁边看到完整原图，调整后原图不变、可重置")
    func singlePageCropKeepsOriginal() async throws {
        let model = ScanReviewModel(captures: [capture(CameraFixtures.single(), mode: .singlePage)], defaultFilter: .original)
        await model.detectBookSpreads()
        try #require(model.pages.count == 1)
        let page = model.pages[0]
        #expect(page.quad == CameraFixtures.pageQuad)
        #expect(page.canEditCrop)

        let cropped = try await model.preview(for: page, using: CoreImageEnhancer())
        let croppedImage = try #require(cropped.image.cgImage)
        // 四角框住 70% × 76% 的原图
        #expect(abs(croppedImage.width - 420) <= 4)
        #expect(abs(croppedImage.height - 608) <= 4)

        let full = try await model.fullOriginal(for: page)
        #expect(full.size == CameraFixtures.photoSize)
        #expect(model.cropGeometry(for: page).quad == CameraFixtures.pageQuad)

        let edited = DocumentQuad(topLeft: CGPoint(x: 0, y: 1), topRight: CGPoint(x: 0.5, y: 1),
                                  bottomRight: CGPoint(x: 0.5, y: 0.5), bottomLeft: CGPoint(x: 0, y: 0.5))
        #expect(model.applyCrop(.init(quad: edited, gutter: nil), toPageWithID: page.id))
        let editedPreview = try await model.preview(for: model.pages[0], using: CoreImageEnhancer())
        let editedImage = try #require(editedPreview.image.cgImage)
        #expect(abs(editedImage.width - 300) <= 4)
        #expect(abs(editedImage.height - 400) <= 4)
        // 原图没有被裁掉：扩回更大的框仍然能看到被裁掉的部分
        #expect(try await model.fullOriginal(for: model.pages[0]).size == CameraFixtures.photoSize)
        #expect(model.applyCrop(.init(quad: .full, gutter: nil), toPageWithID: page.id))
        #expect(model.pages[0].quad == nil)
        let restored = try await model.preview(for: model.pages[0], using: CoreImageEnhancer())
        #expect(try #require(restored.image.cgImage).width == 600)

        #expect(model.applyCrop(model.detectedCropGeometry(for: model.pages[0]), toPageWithID: page.id))
        #expect(model.pages[0].quad == CameraFixtures.pageQuad)
        // 无效（自相交）的四角不应用
        let twisted = DocumentQuad(topLeft: CGPoint(x: 0.9, y: 0.1), topRight: CGPoint(x: 0.1, y: 0.9),
                                   bottomRight: CGPoint(x: 0.9, y: 0.9), bottomLeft: CGPoint(x: 0.1, y: 0.1))
        #expect(!model.applyCrop(.init(quad: twisted, gutter: nil), toPageWithID: page.id))
        #expect(model.pages[0].quad == CameraFixtures.pageQuad)
    }

    @Test("双页拍摄拆成左右两页，调整中缝同时更新两页，还原跨页回到外框")
    func spreadCaptureSplitsAndAdjusts() async throws {
        let model = ScanReviewModel(captures: [capture(CameraFixtures.spread(), mode: .bookSpread),
                                               capture(CameraFixtures.single(), mode: .singlePage)],
                                    defaultFilter: .original)
        await model.detectBookSpreads()
        try #require(model.pages.count == 3)
        let left = model.pages[0], right = model.pages[1]
        #expect(left.spreadID != nil && left.spreadID == right.spreadID)
        #expect(left.isBookPage && right.isBookPage)
        #expect(left.quad?.topRight == CameraFixtures.gutter.top)
        #expect(right.quad?.topLeft == CameraFixtures.gutter.top)
        #expect(model.pages[2].spreadID == nil)

        let geometry = model.cropGeometry(for: right)
        #expect(geometry.quad == CameraFixtures.spreadQuad)
        #expect(geometry.gutter == CameraFixtures.gutter)

        let moved = GutterLine(top: CGPoint(x: 0.6, y: 0.812), bottom: CGPoint(x: 0.6, y: 0.188))
        #expect(model.applyCrop(.init(quad: geometry.quad, gutter: moved), toPageWithID: right.id))
        #expect(model.pages[0].quad?.topRight == moved.top)
        #expect(model.pages[1].quad?.topLeft == moved.top)
        // 中缝贴边（拆不出两页）不应用
        let bad = GutterLine(top: CGPoint(x: 0.0, y: 0.8), bottom: CGPoint(x: 0.0, y: 0.2))
        #expect(!model.applyCrop(.init(quad: geometry.quad, gutter: bad), toPageWithID: right.id))

        let l = try await model.preview(for: model.pages[0], using: CoreImageEnhancer())
        let r = try await model.preview(for: model.pages[1], using: CoreImageEnhancer())
        #expect(try #require(l.image.cgImage).width > (try #require(r.image.cgImage)).width)

        model.currentIndex = 0
        #expect(model.canJoinCurrentSpread)
        model.joinCurrentSpread()
        #expect(model.pages.count == 2)
        #expect(model.pages[0].quad == CameraFixtures.spreadQuad)
        #expect(model.pages[0].spreadID == nil)
    }

    @Test("双页模式没认准中缝：按外框展平成一页，不强行拆；没找到页面时保留整张原图")
    func spreadWithoutGutter() async throws {
        let model = ScanReviewModel(captures: [capture(CameraFixtures.spread(gutter: nil), mode: .bookSpread),
                                               capture(.notFound(.singlePage), mode: .singlePage)],
                                    defaultFilter: .original)
        await model.detectBookSpreads()
        try #require(model.pages.count == 2)
        #expect(model.pages[0].quad == CameraFixtures.spreadQuad)
        #expect(model.pages[0].spreadID == nil)
        #expect(model.pages[1].quad == nil)
        let full = try await model.preview(for: model.pages[1], using: CoreImageEnhancer())
        #expect(try #require(full.image.cgImage).width == 600)
    }
}

@MainActor
struct ScanCameraDemoTests {
    @Test("演示相机（合成书本）：单页 / 双页都能稳定出框并自动拍到一张", arguments: [ScanCaptureMode.singlePage, .bookSpread])
    func demoAutoCaptures(mode: ScanCaptureMode) async throws {
        let source = DemoScanCameraSource()
        let model = ScanCameraModel(source: source, mode: mode)
        var log: [String] = []
        let original = source.onDetection
        source.onDetection = { detection in
            log.append(String(format: "%@ %.3f", detection.status.rawValue, detection.confidence))
            original?(detection)
        }
        await model.start()
        let deadline = ContinuousClock.now + .seconds(20)
        while model.captures.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        model.stop()
        print("[demo \(mode)] frames=\(log.count) stability=\(model.stability) hint=\(model.hint) first=\(log.prefix(3)) last=\(log.suffix(3))")
        #expect(model.captures.count == 1)
        if mode == .bookSpread { #expect(model.captures.first?.detection.gutter != nil) }
    }
}
