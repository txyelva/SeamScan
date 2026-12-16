import Foundation
import SharedKit
import Testing
@testable import ScanSew

@MainActor
struct AppRouterTests {
    @Test("快捷指令在页面尚未出现时保留相册选择或相机请求")
    func preservesShortcutForColdLaunch() throws {
        let router = AppRouter()
        router.selectedTab = .settings
        router.openScreenCaptures(["one"])
        #expect(router.selectedTab == .settings)
        #expect(router.pendingScreenshots == nil)

        router.openScreenCaptures(["older", "newer"])
        #expect(router.selectedTab == .stitch)
        #expect(router.pendingScreenshots == ["older", "newer"])

        router.openCamera()
        #expect(router.selectedTab == .scan)
        let first = try #require(router.pendingCamera)
        router.openCamera()
        #expect(router.pendingCamera != first)
    }

    @Test("长图排在标签栏第一位，并作为冷启动首屏")
    func stitchIsTheLaunchTab() {
        #expect(AppTab.allCases == [.stitch, .scan, .library, .settings])
        #expect(AppTab.allCases.map(\.title) == ["长图", "扫描", "文库", "设置"])
        #expect(AppRouter().selectedTab == .stitch)
    }

    @Test("文库空态的「拍照扫描」切到扫描页并请求打开相机")
    func libraryEmptyStateOpensCamera() {
        let router = AppRouter()
        router.selectedTab = .library
        router.openCamera()
        #expect(router.selectedTab == .scan)
        #expect(router.pendingCamera != nil)
    }

    @Test("待编辑长图：最新一条置顶，其余保持倒序列在下方")
    func pinsNewestPendingJob() {
        let empty = PendingStitchJobs.split([String]())
        #expect(empty.pinned == nil)
        #expect(empty.others.isEmpty)

        let one = PendingStitchJobs.split(["newest"])
        #expect(one.pinned == "newest")
        #expect(one.others.isEmpty)

        let many = PendingStitchJobs.split(["newest", "middle", "oldest"])
        #expect(many.pinned == "newest")
        #expect(many.others == ["middle", "oldest"])
    }

    @Test("正式 URL Scheme 可打开扫描和直播长图任务")
    func handlesSeamScanLinks() throws {
        let router = AppRouter()
        let stitch = try #require(URL(string: "seamscan://stitch?job=example"))
        let scan = try #require(URL(string: "seamscan://scan"))
        #expect(AppLinks.scheme == stitch.scheme)

        // 长图已是默认标签：先离开它，才能确认链接真的切回了长图。
        router.selectedTab = .settings
        router.handle(stitch)
        #expect(router.selectedTab == .stitch)
        #expect(router.pendingStitchJobID == "example")

        router.handle(scan)
        #expect(router.selectedTab == .scan)
    }

    @Test("新截图按顺序提示，跳过的截图不重复提示")
    func proposesOnlyNewBurst() {
        let captures = ["first", "second", "third", "fourth"]
        #expect(PhotoImport.newScreenshotGroup(captures, after: "") == captures)
        #expect(PhotoImport.newScreenshotGroup(captures, after: "second") == ["third", "fourth"])
        #expect(PhotoImport.newScreenshotGroup(captures, after: "third").isEmpty)
        #expect(PhotoImport.newScreenshotGroup(captures, after: "fourth").isEmpty)
        #expect(PhotoImport.newScreenshotGroup(["only"], after: "").isEmpty)
    }
}
