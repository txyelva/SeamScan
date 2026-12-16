#if os(macOS)
import Carbon
import Foundation

public enum HotkeyAction: UInt32, Codable, Sendable, CaseIterable {
    case capture = 1, lastRegion, delayed, ocr, pinClipboard, togglePins, scrollCapture

    public var defaultBinding: HotkeyBinding {
        let keys = [kVK_ANSI_A, kVK_ANSI_X, kVK_ANSI_D, kVK_ANSI_O, kVK_ANSI_S, kVK_ANSI_H, kVK_ANSI_L]
        return HotkeyBinding(keyCode: UInt32(keys[Int(rawValue) - 1]),
                             modifiers: HotkeyBinding.control | HotkeyBinding.shift)
    }
}

public struct HotkeyBinding: Equatable, Codable, Sendable {
    public static let command = UInt32(cmdKey)
    public static let shift = UInt32(shiftKey)
    public static let control = UInt32(controlKey)
    public static let option = UInt32(optionKey)
    public static let allowedModifiers = command | shift | control | option
    public static let defaultCapture = Self(keyCode: UInt32(kVK_ANSI_A), modifiers: control | shift)

    public let keyCode: UInt32
    public let modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var isValid: Bool {
        keyCode < 128 && keyCode != UInt32(kVK_Escape)
            && modifiers & ~Self.allowedModifiers == 0
            && modifiers & (Self.command | Self.control) != 0
    }
}

@MainActor
public final class HotkeyCenter {
    public enum RegistrationError: LocalizedError {
        case invalid, occupied, unavailable

        public var errorDescription: String? {
            switch self {
            case .invalid: "请使用包含 ⌘ 或 ⌃ 的快捷键。"
            case .occupied: "此快捷键已被占用，请试试其他组合。"
            case .unavailable: "无法注册截屏快捷键。"
            }
        }
    }

    private let defaults: UserDefaults
    private var handler: EventHandlerRef?
    private var registrations: [HotkeyAction: EventHotKeyRef] = [:]
    private var scrollRegistrations: [EventHotKeyRef] = []
    private var onScrollControl: ((Bool) -> Void)?
    private var bindings: [HotkeyAction: HotkeyBinding] = [:]
    public var binding: HotkeyBinding { binding(for: .capture) }
    public var onAction: ((HotkeyAction) -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for action in HotkeyAction.allCases {
            if let data = defaults.data(forKey: Self.storageKey(action)),
               let saved = try? JSONDecoder().decode(HotkeyBinding.self, from: data), saved.isValid {
                bindings[action] = saved
            }
        }
    }

    public func binding(for action: HotkeyAction) -> HotkeyBinding {
        bindings[action] ?? action.defaultBinding
    }

    private static func storageKey(_ action: HotkeyAction) -> String {
        action == .capture ? "capture.hotkey" : "capture.hotkey.\(action.rawValue)"
    }

    isolated deinit {
        setScrollControls(nil)
        suspend()
        if let handler { RemoveEventHandler(handler) }
    }

    nonisolated static func registrationError(for status: OSStatus) -> RegistrationError {
        status == eventHotKeyExistsErr ? .occupied : .unavailable
    }

    public func setScrollControls(_ action: ((Bool) -> Void)?) {
        for key in scrollRegistrations { UnregisterEventHotKey(key) }
        scrollRegistrations.removeAll()
        onScrollControl = action
        guard action != nil, handler != nil else { return }
        for (code, id) in [(kVK_Escape, UInt32(100)), (kVK_Return, UInt32(101)), (kVK_ANSI_KeypadEnter, UInt32(102))] {
            var key: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(code), 0, EventHotKeyID(signature: 0x5345414D, id: id),
                                   GetApplicationEventTarget(), 0, &key) == noErr, let key {
                scrollRegistrations.append(key)
            }
        }
    }

    public func suspend() {
        for registration in registrations.values { UnregisterEventHotKey(registration) }
        registrations.removeAll()
    }

    public func register(_ candidate: HotkeyBinding, for action: HotkeyAction = .capture) throws {
        guard candidate.isValid else { throw RegistrationError.invalid }
        guard !HotkeyAction.allCases.contains(where: { $0 != action && binding(for: $0) == candidate })
        else { throw RegistrationError.occupied }
        guard candidate != binding(for: action) || registrations[action] == nil else { return }

        if handler == nil {
            var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard status == noErr, id.signature == 0x5345414D else { return OSStatus(eventNotHandledErr) }
                return MainActor.assumeIsolated {
                    let center = Unmanaged<HotkeyCenter>.fromOpaque(context).takeUnretainedValue()
                    if let action = HotkeyAction(rawValue: id.id) {
                        center.onAction?(action)
                        return noErr
                    }
                    if (100...102).contains(id.id), let action = center.onScrollControl {
                        action(id.id != 100)
                        return noErr
                    }
                    return OSStatus(eventNotHandledErr)
                }
            }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { throw RegistrationError.unavailable }
        }

        var replacement: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x5345414D, id: action.rawValue)
        let status = RegisterEventHotKey(candidate.keyCode, candidate.modifiers, id,
                                         GetApplicationEventTarget(), 0, &replacement)
        guard status == noErr, let replacement else {
            throw Self.registrationError(for: status)
        }
        if let registration = registrations[action] { UnregisterEventHotKey(registration) }
        registrations[action] = replacement
        bindings[action] = candidate
        defaults.set(try JSONEncoder().encode(candidate), forKey: Self.storageKey(action))
    }
}
#endif
