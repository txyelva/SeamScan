#if os(macOS)
import CaptureKit
import CoreGraphics
import Testing

struct ScreenGeometryTests {

    @Test func scrollSourceRectMatchesExactOutputPixels() throws {
        let display = DisplayDescriptor(displayID: 7, appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                        cgBounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                        backingScaleFactor: 1)
        let region = try #require(ScreenGeometry.selection(
            CGRect(x: 302.4, y: 434.4, width: 320.4, height: 466.8), displays: [display]
        ))
        #expect(region.displayLocalPointRect.size != region.pixelRect.size)
        #expect(region.pixelAlignedLocalPointRect == CGRect(x: 302, y: 434, width: 321, height: 468))
    }

    static let primary = DisplayDescriptor(
        displayID: 1, appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        cgBounds: CGRect(x: 0, y: 0, width: 1440, height: 900), backingScaleFactor: 2
    )

    struct Layout: Sendable {
        let secondary: DisplayDescriptor
        let crossing: CGRect
        let primaryClip: CGRect
        let secondaryClip: CGRect

        init(appKit: CGPoint, global: CGPoint, crossing: CGRect, primaryClip: CGRect, secondaryClip: CGRect) {
            secondary = DisplayDescriptor(displayID: 2,
                appKitFrame: CGRect(origin: appKit, size: CGSize(width: 1920, height: 1080)),
                cgBounds: CGRect(origin: global, size: CGSize(width: 1920, height: 1080)),
                backingScaleFactor: 1)
            self.crossing = crossing
            self.primaryClip = primaryClip
            self.secondaryClip = secondaryClip
        }
    }

    static let layouts = [
        Layout(appKit: CGPoint(x: -1920, y: -80), global: CGPoint(x: -1920, y: -100),
               crossing: CGRect(x: -30, y: 100, width: 50, height: 100),
               primaryClip: CGRect(x: 0, y: 100, width: 20, height: 100),
               secondaryClip: CGRect(x: -30, y: 100, width: 30, height: 100)),
        Layout(appKit: CGPoint(x: 100, y: 900), global: CGPoint(x: 100, y: -1080),
               crossing: CGRect(x: 120, y: -30, width: 140, height: 50),
               primaryClip: CGRect(x: 120, y: 0, width: 140, height: 20),
               secondaryClip: CGRect(x: 120, y: -30, width: 140, height: 30)),
        Layout(appKit: CGPoint(x: -100, y: -1080), global: CGPoint(x: -100, y: 900),
               crossing: CGRect(x: 120, y: 880, width: 140, height: 50),
               primaryClip: CGRect(x: 120, y: 880, width: 140, height: 20),
               secondaryClip: CGRect(x: 120, y: 900, width: 140, height: 30)),
    ]

    @Test(arguments: layouts)
    func coordinateRoundTrip(layout: Layout) throws {
        for display in [Self.primary, layout.secondary] {
            let local = CGRect(x: 20, y: 30, width: 140, height: 100)
            let global = local.offsetBy(dx: display.cgBounds.minX, dy: display.cgBounds.minY)
            let appKit = CGRect(x: display.appKitFrame.minX + 20, y: display.appKitFrame.maxY - 130,
                                width: 140, height: 100)
            let scale = display.backingScaleFactor
            let pixels = CGRect(x: 20 * scale, y: 30 * scale, width: 140 * scale, height: 100 * scale)
            #expect(ScreenGeometry.appKitToGlobal(appKit, primaryDisplay: Self.primary) == global)
            #expect(ScreenGeometry.globalToAppKit(global, primaryDisplay: Self.primary) == appKit)
            #expect(ScreenGeometry.globalToLocal(global, display: display) == local)
            #expect(ScreenGeometry.localToGlobal(local, display: display) == global)
            #expect(ScreenGeometry.localToPixels(local, scale: scale) == pixels)
            #expect(ScreenGeometry.pixelsToLocal(pixels, scale: scale) == local)
            let result = try #require(ScreenGeometry.selection(global, displays: [Self.primary, layout.secondary]))
            #expect(result.displayID == display.displayID)
            #expect(result.pointRect == global)
            #expect(result.displayLocalPointRect == local)
            #expect(result.pixelRect == pixels)
            #expect(result.scale == scale)
        }
    }

    @Test(arguments: layouts)
    func clipsToStartingOrLargestDisplay(layout: Layout) throws {
        let displays = [Self.primary, layout.secondary]
        let primary = try #require(ScreenGeometry.selection(layout.crossing, displays: displays, startingDisplayID: 1))
        let secondary = try #require(ScreenGeometry.selection(layout.crossing, displays: displays, startingDisplayID: 2))
        #expect(primary.pointRect == layout.primaryClip)
        #expect(secondary.pointRect == layout.secondaryClip)
        #expect(primary.pixelRect.width == layout.primaryClip.width * 2)
        #expect(primary.pixelRect.height == layout.primaryClip.height * 2)
        #expect(secondary.pixelRect.width == layout.secondaryClip.width)
        #expect(secondary.pixelRect.height == layout.secondaryClip.height)
        #expect(Self.primary.cgBounds.contains(primary.pointRect))
        #expect(layout.secondary.cgBounds.contains(secondary.pointRect))
        #expect(ScreenGeometry.selection(layout.crossing, displays: displays) == secondary)
    }

    @Test func fractionalSelectionAtBottomRightIsIntegralAndInBounds() throws {
        let result = try #require(ScreenGeometry.selection(
            CGRect(x: 1439.8, y: 899.8, width: 1, height: 1), displays: [Self.primary]
        ))
        #expect(result.pixelRect == CGRect(x: 2879, y: 1799, width: 1, height: 1))
    }

    @Test func rejectsEmptyOffscreenAndNonfiniteSelections() {
        let invalid: [CGRect] = [
            .zero, .null, .infinite,
            CGRect(x: 0, y: 0, width: 10, height: 0),
            CGRect(x: 1440, y: 0, width: 10, height: 10),
            CGRect(x: 1, y: 1, width: CGFloat.infinity, height: 1),
        ]
        for rect in invalid {
            #expect(ScreenGeometry.selection(rect, displays: [Self.primary]) == nil)
        }
        #expect(ScreenGeometry.selection(Self.primary.cgBounds, displays: []) == nil)
        #expect(ScreenGeometry.selection(Self.primary.cgBounds, displays: [Self.primary], startingDisplayID: 2) == nil)
    }

    @Test func scaleCheckPrefersValidFilterScale() throws {
        let same = try #require(ScreenGeometry.checkScale(backingScaleFactor: 2, pointPixelScale: 2))
        let different = try #require(ScreenGeometry.checkScale(backingScaleFactor: 2, pointPixelScale: 1))
        #expect(same.scale == 2 && !same.mismatch)
        #expect(different.scale == 1 && different.mismatch)
        #expect(ScreenGeometry.checkScale(backingScaleFactor: 2, pointPixelScale: .nan)?.scale == 2)
        #expect(ScreenGeometry.checkScale(backingScaleFactor: 0, pointPixelScale: nil) == nil)
        let result = try #require(ScreenGeometry.selection(Self.primary.cgBounds, displays: [Self.primary],
                                                             pointPixelScales: [1: 1]))
        #expect(result.scale == 1)
        #expect(result.pixelRect == Self.primary.cgBounds)
    }
}
#endif
