#if os(macOS)
import CoreGraphics
import Testing
import CaptureKit

struct WindowHitTesterTests {
    @Test func usesFrontToBackOrderAndFiltersIneligibleWindows() {
        let frame = CGRect(x: -100, y: 10, width: 200, height: 100)
        let front = CaptureWindow(id: 2, ownerPID: 23, frame: frame, layer: 0, isOnScreen: true)
        let back = CaptureWindow(id: 1, ownerPID: 24, frame: frame.offsetBy(dx: 50, dy: 0),
                                 layer: 0, isOnScreen: true)
        let own = CaptureWindow(id: 3, ownerPID: 10, frame: frame, layer: 0, isOnScreen: true)
        let floating = CaptureWindow(id: 4, ownerPID: 23, frame: frame, layer: 1, isOnScreen: true)
        let hidden = CaptureWindow(id: 5, ownerPID: 23, frame: frame, layer: 0, isOnScreen: false)
        let tester = WindowHitTester(windows: [back, front, own, hidden, floating],
                                     ownPID: 10, frontToBack: [3, 4, 5, 2, 1])
        #expect(tester.window(at: CGPoint(x: 0, y: 50)) == front)
        #expect(tester.window(at: CGPoint(x: 120, y: 50)) == back)
        #expect(tester.window(at: CGPoint(x: 160, y: 50)) == nil)
        let filteredOnly = WindowHitTester(windows: [own, floating, hidden], ownPID: 10, frontToBack: [])
        #expect(filteredOnly.window(at: CGPoint(x: 0, y: 50)) == nil)
    }
}
#endif
