#if os(macOS)
import Foundation

public enum ScreenRecordingStatus: Equatable, Sendable {
    case notDetermined, authorized, denied
}

public enum AccessibilityStatus: Equatable, Sendable {
    case notChecked, authorized, denied
}

public enum FolderBookmarkStatus: Equatable, Sendable {
    case notSelected, available, stale, unavailable
}

public struct PermissionState: Equatable, Sendable {
    public fileprivate(set) var screenRecording: ScreenRecordingStatus
    public fileprivate(set) var accessibility: AccessibilityStatus
    public fileprivate(set) var folderBookmark: FolderBookmarkStatus

    public init(
        screenRecording: ScreenRecordingStatus = .notDetermined,
        accessibility: AccessibilityStatus = .notChecked,
        folderBookmark: FolderBookmarkStatus = .notSelected
    ) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.folderBookmark = folderBookmark
    }
}

@MainActor
public protocol PermissionChecking {
    func preflightScreenRecording() -> Bool
    /// 只有查询 SCShareableContent 成功才返回 true。
    func canReadShareableContent() async -> Bool
    func requestScreenRecording()
    func checkFolderBookmark() -> FolderBookmarkStatus
}

@MainActor
public final class PermissionCenter {
    public private(set) var state: PermissionState
    private let checker: any PermissionChecking
    private var screenCheck: Task<Void, Never>?

    public init(checker: any PermissionChecking, initialState: PermissionState = .init()) {
        self.checker = checker
        self.state = initialState
    }

    /// 首版只重检屏幕录制及已有文件夹书签。并发重检共享同一次系统检查。
    @discardableResult
    public func recheck() async -> PermissionState {
        state.folderBookmark = checker.checkFolderBookmark()
        if let screenCheck {
            await screenCheck.value
            return state
        }

        let check = Task { @MainActor in
            if self.checker.preflightScreenRecording() {
                self.state.screenRecording = await self.checker.canReadShareableContent()
                    ? .authorized : .denied
            } else if self.state.screenRecording != .notDetermined {
                self.state.screenRecording = .denied
            }
            self.screenCheck = nil
        }
        screenCheck = check
        await check.value
        return state
    }

    /// 在用户确认说明后调用。系统设置变更后可再次调用 recheck。
    @discardableResult
    public func requestScreenRecording() async -> PermissionState {
        guard await recheck().screenRecording == .notDetermined else { return state }
        checker.requestScreenRecording()
        state.screenRecording = .denied
        return await recheck()
    }

    public static let screenRecordingExplanation =
        "截屏和滚动截屏需要屏幕录制权限。请在系统设置中允许天衣无缝录制屏幕，然后重新检查。授权后可能需要重新打开应用。系统可能每月提醒你确认是否继续允许。"
    public static let screenRecordingSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
}
#endif
