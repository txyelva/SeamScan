import Foundation
import XCTest

@MainActor
final class CaptureUITests: XCTestCase {
    private let directory = URL.documentsDirectory.appending(path: "acceptance-captures", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        continueAfterFailure = false
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func testSettings() throws {
        let app = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        app.launch()
        let general = app.buttons["com.apple.settings.general"]
        if !general.exists {
            let back = app.navigationBars.buttons.firstMatch
            if back.exists { back.tap() }
        }

        try scroll(app, group: "settings-home", frames: 6, fraction: 0.105, kind: .settings)
        app.terminate()
        app.launch()
        for _ in 0..<8 {
            if general.exists && general.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(general.waitForExistence(timeout: 5))
        general.tap()
        let navigation = app.navigationBars.firstMatch
        XCTAssertTrue(navigation.waitForExistence(timeout: 5))
        XCTAssertTrue(["General", "通用"].contains(navigation.identifier) ||
                      ["General", "通用"].contains(navigation.label), navigation.debugDescription)
        try scroll(app, group: "settings-general", frames: 5, fraction: 0.037, kind: .settings)
    }

    func testSafariArticle() throws {
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.open(try XCTUnwrap(URL(string: "http://127.0.0.1:18731/article.html")))
        let heading = safari.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Marker 000")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 15), safari.debugDescription)

        // A fresh Safari profile can cover the article with a one-time toolbar tip.
        let popover = safari.descendants(matching: .any)["PopoverDismissRegion"]
        if popover.waitForExistence(timeout: 2) {
            let dismiss = safari.buttons["xmark.circle.fill"]
            XCTAssertTrue(dismiss.exists, safari.debugDescription)
            dismiss.tap()
            XCTAssertTrue(popover.waitForNonExistence(timeout: 5), safari.debugDescription)
        }

        try scroll(safari, group: "safari-article", frames: 9, fraction: 0.46, kind: .article)
    }

    func testRepeatedList() throws {
        let app = launchFixture()
        try scroll(app, group: "repeated-list", frames: 6, fraction: 0.48, kind: .list)
    }

    func testShortOverlapAndBounce() throws {
        let app = launchFixture()
        var frames = [try capture(app, group: "short-overlap", index: 0, kind: .list)]
        try moveWithButton("少量重叠", in: app, from: XCTUnwrap(frames[0].contentOrigin))
        frames.append(try capture(app, group: "short-overlap", index: 1, kind: .list))
        try store("short-overlap", frames)

        try moveWithButton("到底", in: app, from: XCTUnwrap(frames[1].contentOrigin))
        var bottom = [try capture(app, group: "bottom-bounce", index: 0, kind: .list)]
        drag(app, fraction: 0.45)
        bottom.append(try capture(app, group: "bottom-bounce", index: 1, kind: .list))
        try store("bottom-bounce", bottom)
    }

    private func moveWithButton(_ title: String, in app: XCUIApplication, from origin: Double) throws {
        let button = app.buttons[title]
        for _ in 0..<3 {
            button.tap()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))
            let reading = app.staticTexts["scroll-position"].value as? String
            if let offset = reading?.split(separator: "|").first.flatMap({ Double($0) }),
               abs(offset + origin) > 1 { return }
        }
        XCTFail("按钮 \(title) 没有移动滚动视图")
    }

    private enum Surface {
        case settings, article, list
    }

    private func launchFixture() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["scroll-position"].waitForExistence(timeout: 5))
        return app
    }

    private func scroll(_ app: XCUIApplication, group: String, frames count: Int, fraction: CGFloat, kind: Surface) throws {
        var frames: [AcceptanceCapture.Frame] = []
        for index in 0..<count {
            let previous = frames.last
            if previous != nil {
                drag(app, fraction: fraction, horizontal: kind == .article ? 0.045 : 0.52)
            }
            let previousMarker = previous?.anchors.compactMap { Int($0.key.dropFirst(7)) }.min()
            var frame = try capture(app, group: group, index: index, kind: kind, previousMarker: previousMarker)
            if kind == .article, let previous {
                // A gesture starting on Safari text can select it instead of scrolling.
                // Retry in the page margin only when the independent anchors show zero movement.
                for horizontal in [0.955, 0.045] {
                    let displacement = measureDisplacement(previous, frame, scale: 1, pixelTolerance: 0)
                    guard displacement.expected == 0 else { break }
                    drag(app, fraction: fraction, horizontal: horizontal)
                    frame = try capture(app, group: group, index: index, kind: kind, previousMarker: previousMarker)
                }
            }
            frames.append(frame)
            try store(group, frames)
        }
    }

    private func drag(_ app: XCUIApplication, fraction: CGFloat, horizontal: CGFloat = 0.52) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: horizontal, dy: 0.79))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: horizontal, dy: 0.79 - fraction))
        start.press(forDuration: 0.06, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.20)
    }

    private func capture(_ app: XCUIApplication, group: String, index: Int, kind: Surface, previousMarker: Int? = nil) throws -> AcceptanceCapture.Frame {
        // Wait for the scroll view (including bottom bounce and toolbar transitions) to settle.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.45))
        let appFrame = app.frame
        let hierarchy = kind == .article ? [] : flatten(try app.snapshot())
        let viewport: CGRect
        let elements: [any XCUIElementSnapshot]
        let contentOrigin: Double?
        let overshoot: Double?
        switch kind {
        case .settings:
            viewport = hierarchy.first { $0.elementType == .collectionView || $0.elementType == .table }?.frame ?? app.frame
            elements = hierarchy.filter { $0.elementType == .cell }
            contentOrigin = nil
            overshoot = nil
        case .article:
            let web = app.webViews.firstMatch
            // Safari's web content is in a remote accessibility tree on iOS 26.
            viewport = web.exists && !web.frame.isEmpty ? web.frame : appFrame.insetBy(dx: 0, dy: 100)
            elements = []
            contentOrigin = nil
            overshoot = nil
        case .list:
            viewport = try XCTUnwrap(hierarchy.first { $0.identifier == "message-list" }).frame
            elements = hierarchy.filter { $0.elementType == .cell && $0.identifier.hasPrefix("message-") }
            let value = try XCTUnwrap(hierarchy.first { $0.identifier == "scroll-position" }?.value as? String)
            let measured = value.split(separator: "|").compactMap { Double($0) }
            XCTAssertEqual(measured.count, 2, value)
            contentOrigin = -(try XCTUnwrap(measured.first))
            overshoot = measured.last
        }

        // Leave the translucent navigation and search chrome out of the Settings oracle.
        let anchorViewport = kind == .settings ? viewport.intersection(appFrame.insetBy(dx: 0, dy: 100)) : viewport
        var anchors = elements.compactMap { element -> AcceptanceCapture.Anchor? in
            let rect = element.frame
            guard !rect.isEmpty, rect.minY >= anchorViewport.minY + 3, rect.maxY <= anchorViewport.maxY - 3 else { return nil }
            let key: String
            switch kind {
            case .settings:
                let label = element.label.isEmpty
                    ? flatten(element).first { $0.elementType == .staticText && !$0.label.isEmpty }?.label ?? ""
                    : element.label
                key = element.identifier.isEmpty ? label : element.identifier
                guard key != "PLACARD" else { return nil }
            case .article:
                key = String(element.label.prefix(10))
            case .list:
                key = element.identifier
            }
            guard !key.isEmpty else { return nil }
            return .init(key: key, minY: rect.minY, maxY: rect.maxY)
        }
        if kind == .article {
            let headings = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Marker ")).allElementsBoundByIndex
            let first = min(max(0, (previousMarker ?? 0) - 2), max(0, headings.count - 16))
            let visibleArticle = viewport.intersection(appFrame.insetBy(dx: 0, dy: 80))
            anchors = headings.dropFirst(first).prefix(16).compactMap { element in
                let rect = element.frame
                guard !rect.isEmpty, rect.minY >= visibleArticle.minY + 3, rect.maxY <= visibleArticle.maxY - 3 else { return nil }
                return .init(key: String(element.label.prefix(10)), minY: rect.minY, maxY: rect.maxY)
            }
        }
        let image = "\(group)-\(String(format: "%02d", index)).png"
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appending(path: image))
        return .init(image: image, pointsWide: appFrame.width, viewportTop: viewport.minY,
                     viewportBottom: viewport.maxY, anchors: anchors, contentOrigin: contentOrigin, overshoot: overshoot)
    }

    private func flatten(_ snapshot: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        [snapshot] + snapshot.children.flatMap(flatten)
    }

    private func store(_ group: String, _ frames: [AcceptanceCapture.Frame]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(AcceptanceCapture(group: group, frames: frames))
        try data.write(to: directory.appending(path: "\(group).json"), options: .atomic)
    }
}
