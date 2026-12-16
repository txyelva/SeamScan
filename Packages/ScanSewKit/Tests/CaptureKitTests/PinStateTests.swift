import CaptureKit
import CoreGraphics
import Testing

struct PinStateTests {
    @Test func individualAndGlobalControls() throws {
        var state = PinState()
        let first = state.add()
        let second = state.add()
        state.setScale(0, for: first)
        state.setScale(10, for: second)
        state.setOpacity(0, for: first)
        state.setOpacity(2, for: second)
        state.toggleCollapsed(first)
        state.enableClickThrough(first)
        state.enableClickThrough(second)
        state.toggleHidden()
        #expect(state.isHidden && state.hasClickThrough)
        let pin = try #require(state.pins.first)
        #expect(pin.scale == 0.1 && pin.opacity == 0.2)
        #expect(pin.size(for: CGSize(width: 400, height: 200)) == CGSize(width: 64, height: 32))
        #expect(state.pins.last?.scale == 8 && state.pins.last?.opacity == 1)
        state.toggleCollapsed(first)
        #expect(state.pins.first?.isCollapsed == false)
        state.toggleHidden()
        #expect(!state.isHidden && state.hasClickThrough)
        state.clearClickThrough()
        #expect(!state.hasClickThrough)
        state.remove(first)
        #expect(state.pins.map(\.id) == [second])
    }
}
