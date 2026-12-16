#if os(macOS)
import CoreGraphics

public struct DisplayDescriptor: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let appKitFrame: CGRect
    /// CG / SCK 全局点坐标。
    public let cgBounds: CGRect
    public let backingScaleFactor: CGFloat

    public init(displayID: CGDirectDisplayID, appKitFrame: CGRect, cgBounds: CGRect, backingScaleFactor: CGFloat) {
        self.displayID = displayID
        self.appKitFrame = appKitFrame
        self.cgBounds = cgBounds
        self.backingScaleFactor = backingScaleFactor
    }
}

/// 选区的 CG / SCK 全局点坐标、显示器局部点坐标与冻结帧裁剪像素坐标。
public struct DisplayRect: Codable, Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let pointRect: CGRect
    public let displayLocalPointRect: CGRect
    public let pixelRect: CGRect
    public let scale: CGFloat

    /// Match the requested output dimensions exactly so ScreenCaptureKit does not resample the selection.
    public var pixelAlignedLocalPointRect: CGRect {
        ScreenGeometry.pixelsToLocal(pixelRect, scale: scale)
    }
}

public enum ScreenGeometry {
    /// AppKit 与 CG / SCK 的矩形换算是同一个变换，主屏顶边是翻转基准。
    public static func appKitToGlobal(_ rect: CGRect, primaryDisplay: DisplayDescriptor) -> CGRect {
        CGRect(x: rect.minX, y: primaryDisplay.appKitFrame.maxY - rect.maxY,
               width: rect.width, height: rect.height)
    }

    public static func globalToAppKit(_ rect: CGRect, primaryDisplay: DisplayDescriptor) -> CGRect {
        appKitToGlobal(rect, primaryDisplay: primaryDisplay)
    }

    public static func globalToLocal(_ rect: CGRect, display: DisplayDescriptor) -> CGRect {
        rect.offsetBy(dx: -display.cgBounds.minX, dy: -display.cgBounds.minY)
    }

    public static func localToGlobal(_ rect: CGRect, display: DisplayDescriptor) -> CGRect {
        rect.offsetBy(dx: display.cgBounds.minX, dy: display.cgBounds.minY)
    }

    /// 保留亚像素精度。只有在生成实际裁剪矩形时才取整。
    public static func localToPixels(_ rect: CGRect, scale: CGFloat) -> CGRect {
        rect.applying(CGAffineTransform(scaleX: scale, y: scale))
    }

    public static func pixelsToLocal(_ rect: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: rect.origin.x / scale, y: rect.origin.y / scale,
               width: rect.width / scale, height: rect.height / scale)
    }

    /// 返回供调用方记录日志的倍率核对结果。有效的 SCK 倍率优先。
    public static func checkScale(
        backingScaleFactor: CGFloat, pointPixelScale: CGFloat?
    ) -> (scale: CGFloat, mismatch: Bool)? {
        let backingValid = backingScaleFactor.isFinite && backingScaleFactor > 0
        if let pointPixelScale, pointPixelScale.isFinite, pointPixelScale > 0 {
            return (pointPixelScale, !backingValid || pointPixelScale != backingScaleFactor)
        }
        return backingValid ? (backingScaleFactor, false) : nil
    }

    /// 优先保留拖拽起始屏。没有起始屏时按覆盖面积选屏，同面积按显示器 ID 取最小值。
    /// 输入与输出的全局矩形均用 CG / SCK 点坐标。
    public static func selection(
        _ globalRect: CGRect, displays: [DisplayDescriptor], startingDisplayID: CGDirectDisplayID? = nil,
        pointPixelScales: [CGDirectDisplayID: CGFloat] = [:]
    ) -> DisplayRect? {
        guard isUsable(globalRect) else { return nil }
        let validDisplays = displays.filter { isUsable($0.cgBounds) }
        let display: DisplayDescriptor?
        if let startingDisplayID {
            display = validDisplays.first { $0.displayID == startingDisplayID }
        } else {
            display = validDisplays.max { lhs, rhs in
                let left = intersectionArea(globalRect, lhs.cgBounds)
                let right = intersectionArea(globalRect, rhs.cgBounds)
                return left == right ? lhs.displayID > rhs.displayID : left < right
            }
        }
        guard let display,
              let scale = checkScale(backingScaleFactor: display.backingScaleFactor,
                                     pointPixelScale: pointPixelScales[display.displayID])?.scale else { return nil }
        let clipped = globalRect.intersection(display.cgBounds)
        guard isUsable(clipped) else { return nil }
        let local = globalToLocal(clipped, display: display)
        let scaled = localToPixels(local, scale: scale)
        let width = floor(display.cgBounds.width * scale)
        let height = floor(display.cgBounds.height * scale)
        guard isUsable(scaled), width.isFinite, height.isFinite else { return nil }
        // 向外取整覆盖所有触及的像素，再限制在显示器完整像素范围内。
        let pixels = scaled.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard isUsable(pixels) else { return nil }
        return DisplayRect(displayID: display.displayID, pointRect: clipped,
                           displayLocalPointRect: local, pixelRect: pixels, scale: scale)
    }

    private static func isUsable(_ rect: CGRect) -> Bool {
        !rect.isInfinite && !rect.isEmpty
            && rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
            && rect.maxX > rect.minX && rect.maxY > rect.minY
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        return intersection.isEmpty ? 0 : intersection.width * intersection.height
    }
}
#endif
