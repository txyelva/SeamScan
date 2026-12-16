#if os(macOS)
import CoreGraphics
import Foundation
import OSLog
import ScreenCaptureKit

public struct FrozenDisplay: Sendable {
    public let descriptor: DisplayDescriptor
    public let image: CGImage
    public let scale: CGFloat
}

@MainActor
public final class CaptureSession {
    public enum Failure: Error {
        case missingDisplay, missingWindow
    }

    public let displays: [FrozenDisplay]
    public let hitTester: WindowHitTester
    private let showsCursor: Bool
    private let windows: [SCWindow]

    private init(displays: [FrozenDisplay], windows: [SCWindow], ownPID: Int32, zOrder: [CGWindowID], showsCursor: Bool) {
        self.displays = displays
        self.windows = windows
        self.showsCursor = showsCursor
        hitTester = WindowHitTester(windows: windows.map {
            CaptureWindow(id: $0.windowID, ownerPID: $0.owningApplication?.processID,
                          frame: $0.frame, layer: $0.windowLayer, isOnScreen: $0.isOnScreen)
        }, ownPID: ownPID, frontToBack: zOrder)
    }

    public static func freeze(displays: [DisplayDescriptor], ownPID: Int32,
                              excluding ownWindowIDs: Set<CGWindowID>, showsCursor: Bool = false) async throws -> CaptureSession {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let excluded = content.windows.filter {
            $0.owningApplication?.processID == ownPID || ownWindowIDs.contains($0.windowID)
        }
        let excludedIDs = Set(excluded.map(\.windowID))
        let zOrder = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        guard !displays.isEmpty else { throw Failure.missingDisplay }
        var frames: [FrozenDisplay] = []
        for descriptor in displays {
            guard let display = content.displays.first(where: { $0.displayID == descriptor.displayID })
            else { throw Failure.missingDisplay }
            let filter = SCContentFilter(display: display, excludingWindows: excluded)
            let scale = ScreenGeometry.checkScale(backingScaleFactor: descriptor.backingScaleFactor,
                                                  pointPixelScale: CGFloat(filter.pointPixelScale))
            guard let scale else { throw Failure.missingDisplay }
            if scale.mismatch {
                Logger(subsystem: "ScanSewMac", category: "Capture").notice(
                    "Display \(descriptor.displayID) uses ScreenCaptureKit scale \(scale.scale)"
                )
            }
            let image = try await capture(filter, size: descriptor.cgBounds.size, scale: scale.scale, showsCursor: showsCursor)
            frames.append(FrozenDisplay(descriptor: descriptor, image: image, scale: scale.scale))
        }
        return CaptureSession(displays: frames, windows: content.windows.filter {
            !excludedIDs.contains($0.windowID)
        }, ownPID: ownPID, zOrder: zOrder, showsCursor: showsCursor)
    }

    public func captureWindow(_ id: CGWindowID) async throws -> CGImage {
        guard let window = windows.first(where: { $0.windowID == id }) else { throw Failure.missingWindow }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        return try await Self.capture(filter, size: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale), showsCursor: showsCursor)
    }

    private static func capture(_ filter: SCContentFilter, size: CGSize, scale: CGFloat, showsCursor: Bool) async throws -> CGImage {
        let config = SCStreamConfiguration()
        config.width = max(1, Int(floor(size.width * scale)))
        config.height = max(1, Int(floor(size.height * scale)))
        config.showsCursor = showsCursor
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
#endif
