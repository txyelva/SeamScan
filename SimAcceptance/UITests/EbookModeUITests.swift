import XCTest

/// On a ScanSew simulator, import a page image from scan-original.pdf into Photos
/// as the newest item before running this test. Set the appearance with simctl ui.
@MainActor
final class EbookModeUITests: XCTestCase {
    func testImportedPageFromReviewToLibraryShare() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: try AcceptanceTarget.appID())
        app.launch()

        let scan = app.buttons["扫描"].firstMatch
        XCTAssertTrue(scan.waitForExistence(timeout: 10), app.debugDescription)
        scan.tap()
        app.buttons["从相册导入"].tap()
        let close = app.buttons.matching(NSPredicate(format: "label IN %@", ["关闭", "Close"])).firstMatch
        if close.waitForExistence(timeout: 3) { close.tap() }
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15), app.debugDescription)
        // Photos is hosted out of process. Its image has a frame but may not report a hit point.
        let frame = photo.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()

        let cropNext = app.buttons["继续"]
        XCTAssertTrue(cropNext.waitForExistence(timeout: 15), app.debugDescription)
        cropNext.tap()

        let mode = app.segmentedControls["document.readingMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 15))
        XCTAssertEqual(mode.buttons.allElementsBoundByIndex.map(\.label), ["扫描页", "电子书"])
        XCTAssertTrue(mode.buttons["扫描页"].isSelected)
        mode.buttons["电子书"].tap()
        let notice = app.staticTexts["文字由本机识别，可能有错字。原貌请看「扫描页」。"]
        let preview = app.descendants(matching: .any)["ebook.pdf"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 90), app.debugDescription)
        XCTAssertFalse(notice.exists, "Build 17 removed the OCR disclaimer banner")
        try capture("review-ebook")
        let share = app.buttons["ebook.share"]
        try selectTypography(in: app, paper: "无衬线", visiblePaper: "无衬线")
        XCTAssertTrue(share.wait(for: \.isEnabled, toEqual: true, timeout: 20))
        try capture("review-modern-large")
        share.tap()
        try assertPDFShare(in: app)
        try capture("review-ebook-share")
        let exitShare = app.buttons.matching(NSPredicate(format: "label IN %@", ["关闭", "Close"])).firstMatch
        if exitShare.waitForExistence(timeout: 2) {
            exitShare.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.39))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.91)))
        }
        XCTAssertTrue(mode.buttons["扫描页"].wait(for: \.isHittable, toEqual: true, timeout: 10))

        mode.buttons["扫描页"].tap()
        let original = app.buttons["原色"]
        let grayscale = app.buttons["灰度"]
        XCTAssertTrue(original.exists)
        (original.isSelected ? grayscale : original).tap()
        mode.buttons["电子书"].tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 90), app.debugDescription)
        try capture("review-ebook-after-filter")

        app.buttons["保存"].tap()
        let library = app.buttons["文库"].firstMatch
        XCTAssertTrue(library.wait(for: \.isHittable, toEqual: true, timeout: 90), app.debugDescription)
        library.tap()
        let newest = app.cells.firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 15), app.debugDescription)
        newest.tap()
        XCTAssertTrue(mode.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(mode.buttons.allElementsBoundByIndex.map(\.label), ["扫描页", "电子书", "文字"])
        XCTAssertTrue(mode.buttons["扫描页"].isSelected)
        try capture("library-pages")
        mode.buttons["文字"].tap()
        XCTAssertTrue(mode.buttons["文字"].isSelected)
        XCTAssertFalse(preview.exists)
        try capture("library-text")
        mode.buttons["电子书"].tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 90), app.debugDescription)
        XCTAssertTrue(share.isEnabled)
        XCTAssertFalse(notice.exists, "Build 17 removed the OCR disclaimer banner")
        XCTAssertTrue(app.buttons["ebook.paper"].label.contains("无衬线"))
        XCTAssertFalse(app.buttons["ebook.textSize"].exists)
        try capture("library-ebook")
        try selectTypography(in: app, paper: "书纸暖白", visiblePaper: "书纸")
        XCTAssertTrue(share.wait(for: \.isEnabled, toEqual: true, timeout: 20))
        try capture("library-warm-medium")
        try selectTypography(in: app, paper: "经典纯白", visiblePaper: "纯白")
        XCTAssertTrue(share.wait(for: \.isEnabled, toEqual: true, timeout: 20))
        try capture("library-white-small")
        share.tap()
        try assertPDFShare(in: app)
        try capture("library-ebook-share")
    }

    private func selectTypography(in app: XCUIApplication, paper: String, visiblePaper: String) throws {
        let paperMenu = app.buttons["ebook.paper"]
        XCTAssertTrue(paperMenu.waitForExistence(timeout: 10))
        paperMenu.tap()
        let choice = app.buttons[paper]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        choice.tap()
        XCTAssertTrue(paperMenu.label.contains(visiblePaper), paperMenu.label)
    }

    private func assertPDFShare(in app: XCUIApplication) throws {
        let pdfTitle = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "原版复刻")).firstMatch
        XCTAssertTrue(pdfTitle.waitForExistence(timeout: 15), app.debugDescription)
        let pdfType = app.descendants(matching: .any)["LP.CaptionBar.BottomCaption"].firstMatch
        XCTAssertTrue(pdfTitle.label.lowercased().hasSuffix(".pdf") || pdfType.label.contains("PDF"),
                      app.debugDescription)
    }

    private func capture(_ name: String) throws {
        let screenshot = XCUIScreen.main.screenshot()
        let output = URL.documentsDirectory.appending(path: "ebook-acceptance", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try screenshot.pngRepresentation.write(to: output.appending(path: "\(name).png"))
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
