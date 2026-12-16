import ImageIO
import Observation
import ScanKit
import UIKit

/// 闪光灯：自动 / 开 / 关。
enum ScanFlashMode: String, CaseIterable, Sendable {
    case auto, on, off

    var next: ScanFlashMode {
        switch self {
        case .auto: .on
        case .on: .off
        case .off: .auto
        }
    }

    var title: String {
        switch self {
        case .auto: "自动"
        case .on: "打开"
        case .off: "关闭"
        }
    }

    var systemImage: String {
        switch self {
        case .auto: "bolt.badge.automatic"
        case .on: "bolt.fill"
        case .off: "bolt.slash"
        }
    }
}

/// 拍下的一张：**完整、未裁切**的原图（编码后的照片数据，按需解码），连同拍照时检测到的页面框和中缝。
/// 裁切只是记录下来的几何信息，到审片页才按它显示展平效果，随时可以在原图上改。
struct ScanCapture: Identifiable, Sendable {
    let id = UUID()
    let photo: Data
    let detection: PageDetection
    let mode: ScanCaptureMode
    let thumbnail: UIImage?

    /// 解码完整原图（方向信息保留在 UIImage 里，审片页统一按方向摆正）。
    func loadOriginal() -> UIImage { UIImage(data: photo) ?? UIImage() }

    /// 原图像素尺寸（摆正后）
    var pixelSize: CGSize? {
        guard let source = CGImageSourceCreateWithData(photo as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }
}

/// 相机画面来源：真机是 AVFoundation，模拟器 / 测试是演示帧。
@MainActor
protocol ScanCameraSource: AnyObject {
    /// 每一帧的检测结果（已经回到主线程）
    var onDetection: ((PageDetection) -> Void)? { get set }
    /// 检测用的模式
    var mode: ScanCaptureMode { get set }
    var preview: ScanCameraPreviewContent { get }
    func start() async -> ScanCameraStartResult
    func stop()
    /// 拍一张完整原图，返回编码后的照片数据
    func capturePhoto(flash: ScanFlashMode) async throws -> Data
}

enum ScanCameraStartResult: Equatable, Sendable {
    case running
    case denied
    case unavailable
}

enum ScanCameraPreviewContent {
    case session(AnyObject)
    case still(UIImage)
    case none
}

/// 扫描相机的状态：模式、闪光灯、自动快门、实时取景框、连拍队列。
@Observable
final class ScanCameraModel: Identifiable {
    enum Phase: Equatable {
        case starting
        case running
        case denied
        case unavailable
    }

    private(set) var phase: Phase = .starting
    private(set) var mode: ScanCaptureMode
    var flash: ScanFlashMode = .auto
    /// 自动快门：只有「找到页面 + 连续静止」才拍，拍过同一页不会连拍
    private(set) var autoCapture: Bool
    private(set) var detection: PageDetection?
    private(set) var stability: Double = 0
    private(set) var captures: [ScanCapture] = []
    private(set) var isCapturing = false
    var errorMessage: String?
    /// 拍照闪白动画计数
    private(set) var shutterCount = 0

    let source: any ScanCameraSource
    private var sessionID: UUID?
    private var stabilizer = QuadStabilizer()
    private let stillDetector = BookPageDetector()

    init(source: any ScanCameraSource, mode: ScanCaptureMode = .singlePage, autoCapture: Bool = true) {
        self.source = source
        self.mode = mode
        self.autoCapture = autoCapture
        source.mode = mode
        source.onDetection = { [weak self] detection in self?.handle(detection) }
    }

    func start() async {
        phase = .starting
        let id = UUID()
        sessionID = id
        let result = await source.start()
        guard sessionID == id, !Task.isCancelled else { return }
        switch result {
        case .running: phase = .running
        case .denied: phase = .denied
        case .unavailable: phase = .unavailable
        }
    }

    func stop() {
        sessionID = nil
        phase = .starting
        source.stop()
    }

    func setMode(_ mode: ScanCaptureMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        source.mode = mode
        stabilizer.reset()
        detection = nil
        stability = 0
    }

    func setAutoCapture(_ enabled: Bool) {
        autoCapture = enabled
        stabilizer.reset()
    }

    var hint: String {
        switch phase {
        case .starting: return "正在打开相机…"
        case .denied: return "需要相机权限"
        case .unavailable: return "相机不可用"
        case .running: break
        }
        guard let detection else { return mode == .bookSpread ? "对准摊开的两页" : "对准一页纸" }
        if detection.status != .found { return "页面边缘不清楚，换个角度或手动拍" }
        if mode == .bookSpread, detection.gutter == nil { return "没认准中缝，拍后可在审片时调整" }
        if autoCapture {
            if detection.confidence < stabilizer.captureConfidence { return "边缘把握不大，不会自动拍，可以手动拍" }
            if !stabilizer.isArmed { return "已拍下，翻到下一页会自动再拍" }
            return stability >= 1 ? "正在拍摄" : "保持稳定，即将自动拍摄"
        }
        return mode == .bookSpread ? "已对准两页和中缝" : "已对准页面"
    }

    func handle(_ detection: PageDetection) {
        guard phase == .running, detection.mode == mode else { return }
        let state = stabilizer.update(detection)
        self.detection = state.detection
        // 拍过这一页、还没翻页：稳定进度不再累积显示
        // 可信度不够自动拍的框也不显示进度（避免「转满了却不拍」）
        let reliable = (state.detection?.confidence ?? 0) >= stabilizer.captureConfidence
        stability = autoCapture && (!stabilizer.isArmed || !reliable) ? 0 : state.stability
        if autoCapture, state.readyToCapture, !isCapturing {
            Task { await capture() }
        }
    }

    /// 拍照：保留完整原图；拍下后用全分辨率的下采样图再检测一次，比实时取景（更小的分析图）更准，
    /// 复核不可信时沿用取景框。
    func capture() async {
        guard phase == .running, !isCapturing else { return }
        isCapturing = true
        stabilizer.didCapture()
        shutterCount += 1
        defer { isCapturing = false }
        let live = detection
        let mode = mode
        do {
            let data = try await source.capturePhoto(flash: flash)
            let detector = stillDetector
            let (still, thumbnail) = await Task.detached(priority: .userInitiated) {
                Self.analyze(data, mode: mode, detector: detector)
            }.value
            let chosen = Self.choose(still: still, live: live, mode: mode)
            captures.append(ScanCapture(photo: data, detection: chosen, mode: mode, thumbnail: thumbnail))
            errorMessage = nil
        } catch {
            errorMessage = "没有拍成，请再按一次快门。"
        }
    }

    func removeLastCapture() {
        guard !captures.isEmpty else { return }
        captures.removeLast()
    }

    nonisolated static func choose(still: PageDetection?, live: PageDetection?, mode: ScanCaptureMode) -> PageDetection {
        if let still, still.status == .found { return still }
        if let live, live.status != .notFound, live.mode == mode { return live }
        if let still, still.status != .notFound { return still }
        return .notFound(mode)
    }

    nonisolated static func analyze(_ data: Data, mode: ScanCaptureMode, detector: BookPageDetector)
        -> (PageDetection?, UIImage?)
    {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return (nil, nil) }
        func load(_ side: Int) -> CGImage? {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        let analysis = load(1280).map { detector.detect($0, mode: mode) }
        let thumbnail = load(240).map { UIImage(cgImage: $0) }
        return (analysis, thumbnail)
    }
}
