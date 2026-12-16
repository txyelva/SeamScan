import XCTest

@MainActor
final class Build18ImportNavigationUITests: XCTestCase {
    func testLight() { exercise("light") }
    func testDark() { exercise("dark") }

    private func exercise(_ appearance: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SCANSEW_AI_ACCEPTANCE"] = appearance
        app.launch()

        app.tabBars.buttons["长图"].tap()
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "从文件或文件夹导入")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        capture(app, appearance, "stitch-import")
        app.tabBars.buttons["扫描"].tap()
        XCTAssertTrue(app.staticTexts["文档扫描"].waitForExistence(timeout: 8))
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        capture(app, appearance, "scan-import")

        app.terminate()
        app.launchEnvironment["SCANSEW_BUILD18_EDITOR"] = "1"
        app.launch()
        app.tabBars.buttons["长图"].tap()
        let more = app.buttons["更多编辑与导出"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        XCTAssertTrue(more.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        more.tap()
        app.buttons["分享"].tap()
        let close = app.navigationBars["分享与导出"].buttons["关闭"]
        XCTAssertTrue(close.waitForExistence(timeout: 20))
        capture(app, appearance, "share-close")
        close.tap()

        app.buttons["调拼缝"].tap()
        let seam = app.buttons["stitch.seam.0"]
        if !seam.isHittable { app.swipeUp() }
        XCTAssertTrue(seam.waitForExistence(timeout: 10))
        seam.tap()
        let back = app.navigationBars["长图"].buttons["返回"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        capture(app, appearance, "seam-back")
        back.tap()
        XCTAssertTrue(seam.exists)
    }

    private func capture(_ app: XCUIApplication, _ appearance: String, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "build18-\(appearance)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
