#if os(macOS)
import CoreGraphics
import Testing
import CaptureKit

struct CaptureSelectionTests {
    let bounds = CGRect(x: 0, y: 0, width: 200, height: 150)

    @Test func dragStandardizesReverseDirectionAndStaysOnStartingScreen() throws {
        let rect = CaptureSelection.drag(from: CGPoint(x: 40, y: 50), to: CGPoint(x: -30, y: 200),
                                         within: bounds, square: false)
        #expect(rect == CGRect(x: 0, y: 50, width: 40, height: 100))
        let display = DisplayDescriptor(displayID: 2, appKitFrame: bounds, cgBounds: bounds.offsetBy(dx: -200, dy: 0),
                                        backingScaleFactor: 2)
        let selection = try #require(ScreenGeometry.selection(ScreenGeometry.localToGlobal(rect, display: display),
                                                              displays: [display], startingDisplayID: 2))
        #expect(selection.pixelRect == CGRect(x: 0, y: 100, width: 80, height: 200))
    }

    @Test func squareLockRespectsTheCloserEdge() {
        let rect = CaptureSelection.drag(from: CGPoint(x: 120, y: 130), to: CGPoint(x: 220, y: 170),
                                         within: bounds, square: true)
        #expect(rect == CGRect(x: 120, y: 130, width: 20, height: 20))
    }

    @Test func nudgesOneOrTenPointsAndClampsWithoutResizing() {
        let rect = CGRect(x: 3, y: 3, width: 50, height: 50)
        #expect(CaptureSelection.nudge(rect, dx: 1, dy: 0, within: bounds) == rect.offsetBy(dx: 1, dy: 0))
        #expect(CaptureSelection.nudge(rect, dx: -10, dy: 10, within: bounds)
                == CGRect(x: 0, y: 13, width: 50, height: 50))
    }

    @Test func capturePhasesAllowConfirmationRetryAndCancellation() {
        #expect(CapturePhase.idle.allows(.freezing))
        #expect(CapturePhase.freezing.allows(.selecting))
        #expect(CapturePhase.selecting.allows(.confirming))
        #expect(CapturePhase.confirming.allows(.selecting))
        #expect(CapturePhase.confirming.allows(.delivering))
        #expect(CapturePhase.delivering.allows(.idle))
        #expect(CapturePhase.selecting.allows(.idle))
        #expect(!CapturePhase.idle.allows(.delivering))
        #expect(!CapturePhase.delivering.allows(.freezing))
    }
}
#endif
