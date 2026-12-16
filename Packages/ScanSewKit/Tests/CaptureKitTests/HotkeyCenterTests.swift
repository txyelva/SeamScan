#if os(macOS)
import Carbon
import Foundation
import Testing
@testable import CaptureKit

struct HotkeyCenterTests {
    @Test func defaultAndCustomBindingsRoundTrip() throws {
        let custom = HotkeyBinding(keyCode: UInt32(kVK_ANSI_2),
                                   modifiers: HotkeyBinding.command | HotkeyBinding.shift)
        for binding in [HotkeyBinding.defaultCapture, custom] {
            #expect(binding.isValid)
            #expect(try JSONDecoder().decode(HotkeyBinding.self, from: JSONEncoder().encode(binding)) == binding)
        }
        #expect(try JSONDecoder().decode(HotkeyAction.self, from: JSONEncoder().encode(HotkeyAction.capture)) == .capture)
    }

    @Test func rejectsUnsupportedKeysAndModifiers() {
        #expect(!HotkeyBinding(keyCode: 0, modifiers: HotkeyBinding.option).isValid)
        #expect(!HotkeyBinding(keyCode: 0, modifiers: 0).isValid)
        #expect(!HotkeyBinding(keyCode: UInt32(kVK_Escape), modifiers: HotkeyBinding.command).isValid)
        #expect(!HotkeyBinding(keyCode: 128, modifiers: HotkeyBinding.command).isValid)
        #expect(!HotkeyBinding(keyCode: 0, modifiers: HotkeyBinding.command | 1).isValid)
    }

    @Test func translatesCarbonConflictSeparatelyFromRegistrationFailure() {
        #expect(HotkeyCenter.registrationError(for: OSStatus(eventHotKeyExistsErr)) == .occupied)
        #expect(HotkeyCenter.registrationError(for: OSStatus(paramErr)) == .unavailable)
    }

    @Test @MainActor func allBindingsPersistIndependentlyAndConflictsAreRejected() throws {
        let name = "ScanSew-Hotkeys-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let center = HotkeyCenter(defaults: defaults)
        let actions = HotkeyAction.allCases
        #expect(actions.count == 7)
        #expect(Set(actions.map { $0.defaultBinding.keyCode }).count == 7)
        #expect(throws: HotkeyCenter.RegistrationError.occupied) {
            try center.register(HotkeyAction.lastRegion.defaultBinding, for: .capture)
        }
        for action in actions {
            let custom = HotkeyBinding(keyCode: 120 - action.rawValue,
                modifiers: HotkeyBinding.control | HotkeyBinding.option | HotkeyBinding.shift)
            try center.register(custom, for: action)
            #expect(HotkeyCenter(defaults: defaults).binding(for: action) == custom)
        }
        #expect(throws: HotkeyCenter.RegistrationError.occupied) {
            try center.register(center.binding(for: .ocr), for: .pinClipboard)
        }
    }

    @Test @MainActor func loadsSavedBindingAndDiscardsInvalidValues() throws {
        let name = "ScanSew-HotkeyTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let custom = HotkeyBinding(keyCode: UInt32(kVK_ANSI_2), modifiers: HotkeyBinding.control)
        defaults.set(try JSONEncoder().encode(custom), forKey: "capture.hotkey")
        #expect(HotkeyCenter(defaults: defaults).binding == custom)
        let invalid = HotkeyBinding(keyCode: UInt32(kVK_ANSI_A), modifiers: HotkeyBinding.option)
        defaults.set(try JSONEncoder().encode(invalid), forKey: "capture.hotkey")
        #expect(HotkeyCenter(defaults: defaults).binding == .defaultCapture)
    }
}
#endif
