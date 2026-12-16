import AVFoundation
import os
import ScanKit
import SwiftUI
import UIKit

/// 真机相机：AVCaptureSession（照片预设，竖屏）+ 实时帧检测 + 拍照输出完整原图。
/// 会话的配置、启停都在自己的串行队列上；帧检测在视频队列上做，忙的时候直接丢帧（不堆积）。
@MainActor
final class AVScanCameraSource: ScanCameraSource {
    var onDetection: ((PageDetection) -> Void)?
    var mode: ScanCaptureMode = .singlePage {
        didSet { controller.setMode(mode) }
    }

    private let controller = CameraController()

    var preview: ScanCameraPreviewContent { .session(controller.session) }

    static var hasCamera: Bool {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
    }

    init() {
        controller.onDetection = { [weak self] detection in
            Task { @MainActor in self?.onDetection?(detection) }
        }
    }

    func start() async -> ScanCameraStartResult {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { return .denied }
        default: return .denied
        }
        guard !Task.isCancelled else { return .unavailable }
        return await controller.start() ? .running : .unavailable
    }

    func stop() { controller.stop() }

    func capturePhoto(flash: ScanFlashMode) async throws -> Data {
        try await controller.capture(flash: flash)
    }
}

/// 不在主线程的相机控制器。AVFoundation 的对象只在 `sessionQueue` / `videoQueue` 上访问。
nonisolated final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "scansew.camera.session")
    private let videoQueue = DispatchQueue(label: "scansew.camera.frames", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var configured = false
    private let state = OSAllocatedUnfairLock(initialState: FrameState())
    private var photoDelegates: [Int64: PhotoDelegate] = [:]
    var onDetection: (@Sendable (PageDetection) -> Void)?

    struct FrameState {
        var mode: ScanCaptureMode = .singlePage
        var lastFrame: TimeInterval = 0
    }

    func setMode(_ mode: ScanCaptureMode) { state.withLock { $0.mode = mode } }

    func start() async -> Bool {
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                if !self.configured { self.configured = self.configure() }
                if self.configured, !self.session.isRunning { self.session.startRunning() }
                continuation.resume(returning: self.configured && self.session.isRunning)
            }
        }
    }

    func stop() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func configure() -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(photoOutput), session.canAddOutput(videoOutput) else { return false }
        session.addInput(input)
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .quality
        if let largest = device.activeFormat.supportedMaxPhotoDimensions.max(by: { $0.width * $0.height < $1.width * $1.height }) {
            photoOutput.maxPhotoDimensions = largest
        }
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        session.addOutput(videoOutput)
        // 竖屏：帧和照片都转成竖直方向，检测结果的归一化坐标与预览、照片一致
        for connection in [videoOutput.connection(with: .video), photoOutput.connection(with: .video)].compactMap({ $0 })
            where connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        if (try? device.lockForConfiguration()) != nil {
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            device.unlockForConfiguration()
        }
        return true
    }

    func capture(flash: ScanFlashMode) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                guard self.session.isRunning, self.photoOutput.connection(with: .video)?.isActive == true else {
                    continuation.resume(throwing: ScanError.processingFailed)
                    return
                }
                let settings: AVCapturePhotoSettings
                if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                    settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                } else {
                    settings = AVCapturePhotoSettings()
                }
                let wanted: AVCaptureDevice.FlashMode = switch flash {
                case .auto: .auto
                case .on: .on
                case .off: .off
                }
                if self.photoOutput.supportedFlashModes.contains(wanted) { settings.flashMode = wanted }
                settings.photoQualityPrioritization = .balanced
                settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
                let id = settings.uniqueID
                let delegate = PhotoDelegate { result in
                    self.sessionQueue.async { self.photoDelegates[id] = nil }
                    continuation.resume(with: result)
                }
                self.photoDelegates[id] = delegate
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)
            }
        }
    }

    // MARK: 帧检测

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        let mode: ScanCaptureMode? = state.withLock { s in
            // 最多每秒 15 帧，检测比帧率慢时视频队列自然丢帧
            guard now - s.lastFrame >= 1.0 / 15 else { return nil }
            s.lastFrame = now
            return s.mode
        }
        guard let mode, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let detection = BookPageDetector.live.detect(
            bgra: base, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), mode: mode
        )
        onDetection?(detection)
    }
}

nonisolated final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, Sendable {
    typealias Completion = @Sendable (Result<Data, Error>) -> Void
    private let pending: OSAllocatedUnfairLock<Completion?>

    init(completion: @escaping Completion) {
        pending = OSAllocatedUnfairLock(initialState: completion)
    }

    // 拍摄中断可能只收到结束回调。取出闭包后在锁外恢复，避免重复恢复或重入。
    func finish(_ result: Result<Data, Error>) {
        let completion = pending.withLock { callback in
            defer { callback = nil }
            return callback
        }
        completion?(result)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        finish(.failure(error ?? ScanError.processingFailed))
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error { finish(.failure(error)); return }
        guard let data = photo.fileDataRepresentation() else { finish(.failure(ScanError.processingFailed)); return }
        finish(.success(data))
    }
}

/// 相机预览层。
struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            // 连接在会话开始后才有：每次布局时确认预览是竖直的
            if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(90),
               connection.videoRotationAngle != 90 {
                connection.videoRotationAngle = 90
            }
        }
    }
}
