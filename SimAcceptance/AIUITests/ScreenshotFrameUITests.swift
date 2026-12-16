import XCTest

@MainActor
final class ScreenshotFrameUITests: XCTestCase {
    private func openEditor() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SCANSEW_AI_ACCEPTANCE"] = "light"
        app.launchEnvironment["SCANSEW_BUILD18_EDITOR"] = "1"
        app.launch()
        app.tabBars.buttons["长图"].tap()

        XCTAssertTrue(app.buttons["截图外框"].waitForExistence(timeout: 30))
        return app
    }

    #if targetEnvironment(simulator)
    func testSaveFramedFixtureToSimulatorPhotos() throws {
        let app = openEditor()
        app.buttons["截图外框"].tap()
        app.buttons["手机"].tap()
        app.buttons["存入相册"].tap()
        let saved = app.alerts["已保存"]
        if !saved.waitForExistence(timeout: 8) {
            let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            if system.alerts.firstMatch.exists {
                throw XCTSkip("模拟器等待系统授权，保留现有权限设置。")
            }
            XCTAssertTrue(saved.waitForExistence(timeout: 8))
        }
        saved.buttons["好"].tap()
        XCTAssertTrue(app.buttons["截图外框"].waitForExistence(timeout: 5))
    }
    #endif

    func testSwitchFramesAndShare() {
        let app = openEditor()
        let menu = app.buttons["截图外框"]
        XCTAssertEqual(menu.value as? String, "无框")
        for style in ["白边", "无框", "Mac 窗口", "手机"] {
            menu.tap()
            let option = app.buttons[style]
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", style), object: menu)
            wait(for: [updated], timeout: 5)
            XCTAssertTrue(app.buttons["调拼缝"].isHittable)
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "UX20-\(style)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app.buttons["更多编辑与导出"].tap()
        XCTAssertTrue(app.buttons["切片导出（无框）"].waitForExistence(timeout: 5))
        app.buttons["分享"].tap()
        let close = app.navigationBars["分享与导出"].buttons["关闭"]
        XCTAssertTrue(close.waitForExistence(timeout: 20))
        close.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertEqual(menu.value as? String, "手机")
    }
}
