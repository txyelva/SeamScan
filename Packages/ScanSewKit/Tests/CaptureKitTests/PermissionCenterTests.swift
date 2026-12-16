#if os(macOS)
import CaptureKit
import Testing

@MainActor
struct PermissionCenterTests {
    private final class MockChecker: PermissionChecking {
        var preflight = false
        var contentAvailable = false
        var grantOnRequest = false
        var folder: FolderBookmarkStatus = .notSelected
        var requests = 0
        var contentChecks = 0

        func preflightScreenRecording() -> Bool { preflight }
        func canReadShareableContent() async -> Bool {
            contentChecks += 1
            return contentAvailable
        }
        func requestScreenRecording() {
            requests += 1
            if grantOnRequest {
                preflight = true
                contentAvailable = true
            }
        }
        func checkFolderBookmark() -> FolderBookmarkStatus { folder }
    }

    @Test func firstCheckDoesNotPrompt() async {
        let mock = MockChecker()
        let center = PermissionCenter(checker: mock)
        #expect(await center.recheck() == PermissionState())
        #expect(mock.requests == 0)
        #expect(mock.contentChecks == 0)
    }

    @Test func explicitRequestCanGrantAccess() async {
        let mock = MockChecker()
        mock.grantOnRequest = true
        let center = PermissionCenter(checker: mock)
        #expect(await center.requestScreenRecording().screenRecording == .authorized)
        #expect(await center.requestScreenRecording().screenRecording == .authorized)
        #expect(mock.requests == 1)
        #expect(center.state.accessibility == .notChecked)
    }

    @Test func deniedRequestCanRecoverThroughSettingsAndDetectRevocation() async {
        let mock = MockChecker()
        let center = PermissionCenter(checker: mock)
        #expect(await center.requestScreenRecording().screenRecording == .denied)
        #expect(await center.recheck().screenRecording == .denied)
        #expect(mock.requests == 1)
        mock.preflight = true
        #expect(await center.recheck().screenRecording == .denied)
        mock.contentAvailable = true
        #expect(await center.recheck().screenRecording == .authorized)
        mock.preflight = false
        #expect(await center.recheck().screenRecording == .denied)
    }

    @Test(arguments: [FolderBookmarkStatus.notSelected, .available, .stale, .unavailable])
    func readsExistingBookmarkStatus(folder: FolderBookmarkStatus) async {
        let mock = MockChecker()
        mock.folder = folder
        let center = PermissionCenter(checker: mock)
        #expect(await center.recheck().folderBookmark == folder)
        #expect(mock.requests == 0)
    }

    @Test func explanationAndSystemSettingsLink() {
        #expect(PermissionCenter.screenRecordingExplanation.contains("授权后可能需要重新打开应用"))
        #expect(PermissionCenter.screenRecordingExplanation.contains("每月"))
        #expect(PermissionCenter.screenRecordingSettingsURL.scheme == "x-apple.systempreferences")
        #expect(PermissionCenter.screenRecordingSettingsURL.query == "Privacy_ScreenCapture")
    }
}
#endif
