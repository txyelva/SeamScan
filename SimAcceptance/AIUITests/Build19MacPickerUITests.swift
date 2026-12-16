import XCTest

@MainActor
final class Build19MacPickerUITests: XCTestCase {
    func testLight() { exercise("light") }
    func testDark() { exercise("dark") }

    func testPhoneSystemPicker() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SCANSEW_AI_ACCEPTANCE"] = "light"
        app.launch()

        app.tabBars.buttons["扫描"].tap()
        app.buttons["从相册导入"].tap()
        XCTAssertTrue(app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
            .waitForExistence(timeout: 12))
        XCTAssertFalse(app.navigationBars["选照片"].exists)
        capture(app, "light", "phone-system-picker")
    }

    func testScanSelection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SCANSEW_AI_ACCEPTANCE"] = "light"
        app.launchEnvironment["SCANSEW_FORCE_INLINE_PHOTOS_PICKER"] = "1"
        app.launch()
        app.tabBars.buttons["扫描"].tap()
        app.buttons["从相册导入"].tap()

        let bar = app.navigationBars["选照片"]
        XCTAssertTrue(bar.buttons["取消"].waitForExistence(timeout: 8))
        let intro = app.buttons["好"]
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 12))
        if intro.exists {
            intro.tap()
            XCTAssertTrue(intro.waitForNonExistence(timeout: 8))
        }
        capture(app, "light", "scan-grid")
        bar.buttons["搜索与相册"].tap()
        XCTAssertTrue(bar.buttons["取消"].isHittable)
        capture(app, "light", "browse")
        bar.buttons["隐藏搜索与相册"].tap()
        // The grid comes from a remote view. Use its screen frame to tap the cell.
        let center = CGVector(dx: photo.frame.midX, dy: photo.frame.midY)
        app.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
        let use = bar.buttons["使用"]
        XCTAssertTrue(use.waitForExistence(timeout: 8))
        use.tap()
        XCTAssertTrue(app.navigationBars["调整纸张边缘"].waitForExistence(timeout: 12))
        capture(app, "light", "scan-crop")
    }

    private func exercise(_ appearance: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SCANSEW_AI_ACCEPTANCE"] = appearance
        app.launchEnvironment["SCANSEW_FORCE_INLINE_PHOTOS_PICKER"] = "1"
        app.launch()

        app.tabBars.buttons["长图"].tap()
        checkCancel(app, appearance, entry: "选截图拼接", title: "选截图", name: "screenshots")
        checkCancel(app, appearance, entry: "录屏转长图", title: "选录屏", name: "video")
        app.buttons["滚动截长图"].tap()
        let guide = app.navigationBars["滚动截长图"]
        XCTAssertTrue(guide.waitForExistence(timeout: 8))
        let back = guide.buttons.firstMatch
        XCTAssertTrue(back.exists && back.isHittable)
        capture(app, appearance, "native-back")

        let leftEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.48))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.48))
        leftEdge.press(forDuration: 0.05, thenDragTo: right)
        XCTAssertTrue(guide.waitForNonExistence(timeout: 8))

        app.tabBars.buttons["扫描"].tap()
        checkCancel(app, appearance, entry: "从相册导入", title: "选照片", name: "scan")
    }

    private func checkCancel(
        _ app: XCUIApplication, _ appearance: String, entry: String, title: String, name: String
    ) {
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", entry)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        if !button.isHittable { app.swipeUp() }
        button.tap()
        let bar = app.navigationBars[title]
        let cancel = bar.buttons["取消"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 8))
        XCTAssertFalse(bar.buttons["完成"].isEnabled)
        capture(app, appearance, name)
        cancel.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 8))
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 8))
    }

    private func capture(_ app: XCUIApplication, _ appearance: String, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "build19-\(appearance)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
