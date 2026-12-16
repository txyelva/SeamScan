#if os(macOS)
import CaptureKit
import CoreGraphics
import Foundation
import Testing

struct CapturePreferencesTests {
    @Test func lastRegionAndDeliveryPreferencesPersist() throws {
        let suite = "ScanSew-CapturePreferencesTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = CapturePreferences(defaults: defaults)
        #expect(prefs.crosshair && prefs.copyOnSave && prefs.standardRGB)
        #expect(prefs.doubleClick == .copy && prefs.format == .png)
        #expect(prefs.pinCorner == 8 && prefs.pinOpacity == 1)
        #expect(prefs.lastRegion == nil)
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let display = DisplayDescriptor(displayID: 42, appKitFrame: bounds, cgBounds: bounds, backingScaleFactor: 2)
        let region = try #require(ScreenGeometry.selection(CGRect(x: 10, y: 20, width: 50, height: 60),
            displays: [display], startingDisplayID: 42, pointPixelScales: [42: 2]))
        prefs.lastRegion = region
        defaults.set("save", forKey: "capture.doubleClick")
        defaults.set(false, forKey: "capture.copyOnSave")
        defaults.set(true, forKey: "capture.ocrCopyOnly")
        defaults.set(true, forKey: "capture.ocrMerge")
        defaults.set("close", forKey: "capture.pinDoubleClick")
        defaults.set(25.0, forKey: "capture.pinCorner")
        defaults.set(0.5, forKey: "capture.pinOpacity")
        defaults.set(true, forKey: "capture.pinSingleSpace")
        let reloaded = CapturePreferences(defaults: defaults)
        #expect(reloaded.lastRegion == region)
        #expect(reloaded.doubleClick == .save && !reloaded.copyOnSave)
        #expect(reloaded.ocrCopyOnly && reloaded.ocrMerge)
        #expect(reloaded.pinDoubleClick == .close && reloaded.pinCorner == 24)
        #expect(reloaded.pinSingleSpace && reloaded.pinOpacity == 0.5)
        reloaded.lastRegion = nil
        #expect(prefs.lastRegion == nil)
    }
}
#endif
