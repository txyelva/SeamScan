import XCTest

@MainActor
final class AIRestoreUITests: XCTestCase {
    func testLight() { exercise(appearance: "light") }
    func testDark() { exercise(appearance: "dark") }

    func testReviewSavesAndOpensAISetup() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SCANSEW_AI_ACCEPTANCE"] = "dark"
        app.launchArguments += ["-ScanSewCameraDemo", "-ScanSewDemoPolish", "-ScanSewDemoPolishOff",
                                "-ScanSewDemoApplyAll"]
        app.launch()
        let mode = app.segmentedControls["document.readingMode"]
        if !mode.buttons["电子书"].waitForExistence(timeout: 8) {
            let scan = app.tabBars.buttons["扫描"]
            wait(scan)
            scan.tap()
            wait(mode.buttons["电子书"])
        }
        mode.buttons["电子书"].tap()
        let action = app.buttons["ai.review.restore"]
        wait(action)
        XCTAssertTrue(action.wait(for: \.isEnabled, toEqual: true, timeout: 45))
        capture(app, "dark", "10-review-entry")
        action.tap()
        wait(app.navigationBars["AI 模型与供应商"], timeout: 60)
        app.buttons["关闭"].tap()
        wait(app.buttons["ai.ebook.restore"])
        capture(app, "dark", "11-saved-document")
    }

    private func exercise(appearance: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SCANSEW_AI_ACCEPTANCE"] = appearance
        app.launch()
        wait(app.navigationBars["设置"])
        app.buttons["AI 模型与供应商"].tap()
        wait(app.navigationBars["AI 模型与供应商"])
        addProvider(app, appearance: appearance, group: 0, name: "火山方舟 Coding Plan")

        app.tabBars.buttons["文库"].tap()
        let sample = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "河岸观测验收样张")).firstMatch
        wait(sample)
        sample.tap()
        app.buttons["文字"].tap()
        wait(app.buttons["ai.text.restore"])
        app.buttons["电子书"].tap()
        wait(app.descendants(matching: .any)["ebook.pdf"].firstMatch, timeout: 60)
        XCTAssertFalse(app.descendants(matching: .any)["ebook.textSize"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "可能有错字")).firstMatch.exists,
                       "The local OCR disclaimer banner is gone in Build 17")
        XCTAssertFalse(app.segmentedControls["ai.ebook.version"].exists, "No second segmented row")
        capture(app, appearance, "02-local")

        // The first fetched model refuses images: the run stops fast and offers the other model.
        app.buttons["ai.ebook.restore"].tap()
        let start = app.buttons["开始生成"]
        wait(start)
        XCTAssertTrue(start.isEnabled, "Fetched models are selectable without any image test.")
        capture(app, appearance, "03-request")
        start.tap()
        let rejected = app.alerts["模型不支持识图"]
        wait(rejected, timeout: 30)
        capture(app, appearance, "03r-rejected")
        rejected.buttons["改用 mock-vision 重试"].tap()

        let progress = app.descendants(matching: .any)["ai.ebook.progress"].firstMatch
        wait(progress)
        capture(app, appearance, "03a-progress")
        // Finishing lands on the AI edition with a compact failure badge for the truncated page.
        let badge = app.buttons["ai.ebook.failureDetails"]
        wait(badge, timeout: 60)
        wait(app.descendants(matching: .any)["ai.ebook.pdf"].firstMatch, timeout: 60)
        XCTAssertTrue(app.buttons["ai.ebook.version"].label.contains("AI 还原"))
        let hold = app.descendants(matching: .any)["ai.ebook.holdOriginal"].firstMatch
        wait(hold)
        XCTAssertTrue(hold.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        capture(app, appearance, "04-ai-pdf")

        badge.tap()
        wait(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "模型输出未完成")).firstMatch)
        let retryFailed = app.buttons["重试失败页"]
        wait(retryFailed)
        XCTAssertTrue(retryFailed.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        capture(app, appearance, "04b-failures")
        retryFailed.tap()
        let retry = app.buttons["开始生成"]
        wait(retry)
        XCTAssertTrue(retry.isEnabled)
        app.buttons["取消"].tap()

        let version = app.buttons["ai.ebook.version"]
        wait(version)
        version.tap()
        let local = app.buttons["本地复刻"]
        wait(local)
        capture(app, appearance, "04m-menu")
        local.tap()
        wait(app.descendants(matching: .any)["ebook.pdf"].firstMatch)
        version.tap()
        app.buttons["AI 还原"].firstMatch.tap()
        wait(app.descendants(matching: .any)["ai.ebook.pdf"].firstMatch)

        wait(hold)
        hold.press(forDuration: 0.5)
        wait(app.descendants(matching: .any)["ai.ebook.pdf"].firstMatch)
        app.buttons["ai.ebook.proofread"].tap()
        wait(app.navigationBars["校对原图"])
        let pagePicker = app.buttons["ai.proofread.page"]
        wait(pagePicker)
        pagePicker.tap()
        let third = app.buttons["第 3 页"]
        wait(third)
        third.tap()
        let heading = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value CONTAINS %@",
                                                           "ai.proofread.segment.", "河岸观测手记")).firstMatch
        wait(heading)
        capture(app, appearance, "05-proofread")
        let text = app.textFields[heading.identifier]
        text.tap()
        text.typeKey("a", modifierFlags: .command)
        text.typeText("REVIEW PLUS")
        XCTAssertEqual(text.value as? String, "REVIEW PLUS")
        app.buttons["ai.proofread.save"].tap()
        XCTAssertTrue(app.navigationBars["校对原图"].waitForNonExistence(timeout: 15))
        wait(app.descendants(matching: .any)["ai.ebook.pdf"].firstMatch)

        app.buttons["文字"].tap()
        let textVersion = app.buttons["ai.text.version"]
        wait(textVersion)
        XCTAssertTrue(textVersion.label.contains("AI 校对"))
        wait(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "REVIEW PLUS")).firstMatch)
        capture(app, appearance, "09-ai-text")
        app.buttons["电子书"].tap()
        wait(app.descendants(matching: .any)["ai.ebook.pdf"].firstMatch)
        let share = app.buttons["ebook.share"]
        wait(share)
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: share)
        waitForExpectations(timeout: 30)
        capture(app, appearance, "07-corrected-pdf")
        share.tap()
        let pdfTitle = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "AI还原版")).firstMatch
        XCTAssertTrue(pdfTitle.waitForExistence(timeout: 15), app.debugDescription)
        capture(app, appearance, "08-share")
        app.terminate()
    }

    private func addProvider(_ app: XCUIApplication, appearance: String, group: Int, name: String) {
        let add = app.descendants(matching: .any)["ai.provider.add.\(group)"].firstMatch
        wait(add)
        add.tap()
        app.buttons[name].tap()
        let key = app.secureTextFields["ai.provider.key"]
        wait(key)
        key.tap()
        key.typeText("acceptance-only")
        let fetch = app.buttons["ai.provider.fetchModels"]
        if !fetch.isHittable { app.swipeUp() }
        wait(fetch)
        fetch.tap()
        wait(app.descendants(matching: .any)["ai.model.row.mock-text-only"].firstMatch)
        wait(app.descendants(matching: .any)["ai.model.row.mock-vision"].firstMatch)
        XCTAssertFalse(app.switches["支持识图"].exists, "No per-model vision toggle")
        capture(app, appearance, "01-settings-models")
        app.swipeUp()
        let result = app.descendants(matching: .any)["ai.provider.result"].firstMatch
        wait(result)
        XCTAssertTrue(result.label.hasPrefix("已添加 2 个模型"), result.label)
        app.swipeDown()
        app.buttons["保存"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    private func testImage(_ app: XCUIApplication) {
        let test = app.buttons["带图测试连接"]
        if !test.isHittable { app.swipeUp() }
        wait(test)
        test.tap()
        wait(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "图片识别通过")).firstMatch)
    }

    private func wait(_ element: XCUIElement, timeout: TimeInterval = 15) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "Missing \(element)")
    }

    private func capture(_ app: XCUIApplication, _ appearance: String, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(appearance)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

}
