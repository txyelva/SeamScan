import Foundation
import XCTest

/// Duo 侧栏：从 ScanSew 首页「选截图拼接」真实入口选 3 张图进编辑页，截取「侧栏」切换的出现 / 隐藏状态。
/// 用法：先 `xcrun simctl addmedia` 加入 3 张普通竖屏截图和 3 张 Duo 外屏截图（`build/user-fixtures/`；Duo 的 JPG
/// 要先转成 EXIF UserComment = Screenshot、拍摄日期 12 月 8 日的 PNG，系统照片选择器才把它们列为截屏），
/// 再运行 SimAcceptance 方案的这个测试。截图写到 `SCANSEW_UI_SHOTS`（测试运行环境变量，默认 /tmp）。
@MainActor
final class SideRailEditorUITests: XCTestCase {
    private var output: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["SCANSEW_UI_SHOTS"] ?? NSTemporaryDirectory(),
            isDirectory: true)
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    /// 3 张 Duo 外屏截图：出现「侧栏」切换，默认单份侧栏，再切到「裁去侧栏」「原样」。
    func testDuoShowsSideRailSwitch() throws {
        let app = try openEditor(duo: true)
        let rail = app.segmentedControls["stitch.sideRail"]
        XCTAssertTrue(rail.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(rail.buttons["单份侧栏"].isSelected)
        XCTAssertFalse(app.staticTexts["有 2 处需要确认"].exists || app.staticTexts["有 1 处需要确认"].exists, "Duo 拼缝不该标橙")
        settle()
        save(app, "editor-duo-single-chrome")
        rail.buttons["裁去侧栏"].tap()
        settle()
        save(app, "editor-duo-crop-rail")
        rail.buttons["原样"].tap()
        settle()
        save(app, "editor-duo-keep-original")
        rail.buttons["单份侧栏"].tap()
        settle()
        XCTAssertTrue(app.buttons["调拼缝"].exists)
        app.buttons["调拼缝"].tap()
        settle()
        save(app, "editor-duo-seam-overview")
        XCTAssertFalse(rail.exists, "调拼缝时不显示侧栏切换")
    }

    /// 3 张普通竖屏 固定背景应用 首页截图：没有「侧栏」切换。
    func testPlainScreenshotsHideSideRailSwitch() throws {
        let app = try openEditor(duo: false)
        XCTAssertTrue(app.buttons["调拼缝"].waitForExistence(timeout: 30), app.debugDescription)
        settle()
        XCTAssertFalse(app.segmentedControls["stitch.sideRail"].exists)
        save(app, "editor-plain-no-rail")
    }

    // MARK: -

    private func openEditor(duo: Bool) throws -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: try AcceptanceTarget.appID())
        app.terminate()
        app.launch()
        let tab = app.tabBars.buttons["长图"]
        if tab.waitForExistence(timeout: 10) { tab.tap() }
        let pick = app.buttons["选截图拼接"]
        XCTAssertTrue(pick.waitForExistence(timeout: 10), app.debugDescription)
        pick.tap()
        // 系统照片选择器（进程外，元素挂在 App 的层级里）。先关掉首次使用的说明卡片
        let close = app.buttons["关闭"].firstMatch
        if close.waitForExistence(timeout: 8) { close.tap() }
        let photos = app.images.matching(identifier: "PXGGridLayout-Info")
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.5))
        // 选择器只列「截屏」。普通竖屏样本拍摄于 12 月 7 日；Duo 外屏样本转成带截屏标记的 PNG、日期 12 月 8 日
        let all = photos.allElementsBoundByIndex
        print("[picker] \(all.map(\.label))")
        let chosen = all.filter { $0.label.contains(duo ? "12月08日" : "12月07日") }
        XCTAssertEqual(chosen.count, 3, app.debugDescription)
        // 选中后元素标签会变，先记下位置再逐个点。选择器最新的在前；App 未授权读取拍摄时间时按点选顺序拼接，
        // 所以从最早的一张点起
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for frame in chosen.map(\.frame).reversed() {
            origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        }
        let add = ["添加", "Add", "完成", "Done"].lazy.map { app.buttons[$0] }.first { $0.exists }
        XCTAssertNotNil(add, app.debugDescription)
        add?.tap()
        return app
    }

    private func settle() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 2.5)) }

    private func save(_ app: XCUIApplication, _ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        try? shot.pngRepresentation.write(to: output.appending(path: "\(name).png"))
    }
}
