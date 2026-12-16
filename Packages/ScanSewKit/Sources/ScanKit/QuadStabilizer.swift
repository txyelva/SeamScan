import CoreGraphics
import Foundation

/// 实时取景的时序平滑与自动拍照判定。每来一帧检测结果调用一次 `update`。
///
/// - 小幅抖动：对四角和中缝做指数平滑，取景框不跟着噪声乱跳。
/// - 大幅跳变（换了一个候选，或真的移动了相机）：新位置要连续出现 `jumpConfirmFrames` 帧才切过去，
///   单帧离谱的结果（斜三角、碎块框）直接丢掉。
/// - 丢失：连续 `lostFrames` 帧没有可信结果才清空，短暂遮挡（翻页的手）不闪烁。
/// - 自动拍：只有 `.found` 且四角基本不动地连续 `stableFramesRequired` 帧才算稳定；
///   拍过一次后要先出现一次明显变化（翻页、移开）才重新允许自动拍，避免同一页连拍。
public struct QuadStabilizer: Sendable {
    public struct State: Equatable, Sendable {
        /// 显示用的检测结果（已平滑）。nil = 没有可显示的框
        public var detection: PageDetection?
        /// 0...1：稳定进度（用于取景框上的进度提示）
        public var stability: Double
        /// 可以自动拍照
        public var readyToCapture: Bool
    }

    /// 平滑系数（新值权重）
    public var smoothing = 0.45
    /// 角点移动超过这个值（归一化）视为跳变
    public var jumpThreshold = 0.07
    /// 角点移动低于这个值视为静止
    public var stillThreshold = 0.012
    public var jumpConfirmFrames = 3
    public var lostFrames = 6
    public var stableFramesRequired = 10
    /// 自动拍需要的最低可信度
    public var captureConfidence = 0.6

    private var current: PageDetection?
    private var pending: PageDetection?
    private var pendingCount = 0
    private var missing = 0
    private var stillCount = 0
    private var armed = true

    public init() {}

    /// 是否允许自动拍（拍过一页后为 false，直到画面明显变化）
    public var isArmed: Bool { armed }

    /// 拍照之后调用：同一页不再自动拍，直到画面明显变化。
    public mutating func didCapture() {
        armed = false
        stillCount = 0
    }

    public mutating func reset() {
        current = nil; pending = nil; pendingCount = 0; missing = 0; stillCount = 0; armed = true
    }

    public mutating func update(_ detection: PageDetection?) -> State {
        guard let detection, detection.status != .notFound, detection.quad.isValid else {
            missing += 1
            pending = nil; pendingCount = 0
            stillCount = 0
            if missing >= 2 { armed = true }   // 画面里暂时没有页面（翻页、移开）：下一页可以自动拍
            if missing >= lostFrames { current = nil }
            return state()
        }
        missing = 0
        guard let previous = current, previous.mode == detection.mode else {
            current = detection
            stillCount = 0
            return state()
        }
        let motion = previous.quad.maximumCornerDistance(to: detection.quad)
        if motion > jumpThreshold {
            stillCount = 0
            armed = true
            if let p = pending, p.quad.maximumCornerDistance(to: detection.quad) <= jumpThreshold {
                pendingCount += 1
                pending = detection
            } else {
                pending = detection
                pendingCount = 1
            }
            if pendingCount >= jumpConfirmFrames {
                current = detection
                pending = nil; pendingCount = 0
            }
            return state()
        }
        pending = nil; pendingCount = 0
        var blended = detection
        blended.quad = Self.blend(previous.quad, detection.quad, smoothing)
        if let a = previous.gutter, let b = detection.gutter {
            blended.gutter = GutterLine(top: Self.mix(a.top, b.top, smoothing), bottom: Self.mix(a.bottom, b.bottom, smoothing))
        }
        blended.confidence = previous.confidence * (1 - smoothing) + detection.confidence * smoothing
        if !blended.quad.isValid { blended = detection }
        current = blended
        if motion <= stillThreshold, detection.status == .found, detection.confidence >= captureConfidence {
            stillCount += 1
        } else {
            stillCount = 0
        }
        return state()
    }

    private func state() -> State {
        let progress = min(1, Double(stillCount) / Double(stableFramesRequired))
        let ready = armed && current != nil && stillCount >= stableFramesRequired
            && (current?.status == .found) && (current?.confidence ?? 0) >= captureConfidence
        return State(detection: current, stability: current == nil ? 0 : progress, readyToCapture: ready)
    }

    static func mix(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    static func blend(_ a: DocumentQuad, _ b: DocumentQuad, _ t: Double) -> DocumentQuad {
        DocumentQuad(corners: zip(a.corners, b.corners).map { mix($0, $1, t) })
    }
}
