#if os(macOS)
import CoreGraphics
import Foundation
import StitchKit

public struct CapturePreferences {
    public enum DoubleClick: String, CaseIterable, Sendable { case copy, save, pin }
    public enum Format: String, CaseIterable, Sendable { case png, jpg }
    public enum PinDoubleClick: String, CaseIterable, Sendable { case collapse, close }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var screenshotFrame: ScreenshotFrame { ScreenshotFrame(rawValue: string("frame")) ?? .plain }
    public var crosshair: Bool { flag("crosshair", initial: true) }
    public var showsCursor: Bool { flag("cursor") }
    public var standardRGB: Bool { flag("srgb", initial: true) }
    public var corner: Double { number("corner", initial: 0, range: 0...36) }
    public var shadow: Double { flag("shadow") ? number("shadowRadius", initial: 12, range: 0...36) : 0 }
    public var shadowColor: CGColor {
        guard let rgb = defaults.array(forKey: "capture.shadowColor") as? [Double],
              rgb.count == 3, rgb.allSatisfy({ $0.isFinite && (0...1).contains($0) })
        else { return CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.52) }
        return CGColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 0.52)
    }
    public var doubleClick: DoubleClick { DoubleClick(rawValue: string("doubleClick")) ?? .copy }
    public var format: Format { Format(rawValue: string("format")) ?? .png }
    public var jpgQuality: Double { number("jpgQuality", initial: 0.9, range: 0.1...1) }
    public var copyOnSave: Bool { flag("copyOnSave", initial: true) }
    public var sound: Bool { flag("sound") }
    public var delay: Int { defaults.integer(forKey: "capture.delay") == 5 ? 5 : 3 }
    public var ocrMerge: Bool { flag("ocrMerge") }
    public var ocrCopyOnly: Bool { flag("ocrCopyOnly") }
    public var pinDoubleClick: PinDoubleClick { PinDoubleClick(rawValue: string("pinDoubleClick")) ?? .collapse }
    public var pinCorner: Double { number("pinCorner", initial: 8, range: 0...24) }
    public var pinOpacity: Double { number("pinOpacity", initial: 1, range: 0.2...1) }
    public var pinSingleSpace: Bool { flag("pinSingleSpace") }

    public var lastRegion: DisplayRect? {
        get {
            defaults.data(forKey: "capture.lastRegion").flatMap {
                try? JSONDecoder().decode(DisplayRect.self, from: $0)
            }
        }
        nonmutating set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "capture.lastRegion")
        }
    }

    private func flag(_ key: String, initial: Bool = false) -> Bool {
        defaults.object(forKey: "capture." + key) as? Bool ?? initial
    }

    private func string(_ key: String) -> String { defaults.string(forKey: "capture." + key) ?? "" }

    private func number(_ key: String, initial: Double, range: ClosedRange<Double>) -> Double {
        let value = defaults.object(forKey: "capture." + key) as? Double ?? initial
        return value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : initial
    }
}
#endif
