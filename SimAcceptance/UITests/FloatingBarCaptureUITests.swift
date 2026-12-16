import Foundation
import XCTest

/// M1-overlay-bar：iOS 26 系统 App 里压在内容上的悬浮标签栏（Liquid Glass，半透明、不通栏）。
/// 每屏另记录标签栏和顶部导航栏在屏幕上的位置，验收时检查长图中间有没有夹进这些栏。
@MainActor
final class FloatingBarCaptureUITests: XCTestCase {
    private let directory = URL.documentsDirectory.appending(path: "acceptance-captures", directoryHint: .isDirectory)
    /// 每次拖动的屏幕比例，长短不一：既有大段重叠，也有只剩一两行的重叠
    private let strokes: [CGFloat] = [0.42, 0.55, 0.30, 0.50, 0.38]

    override func setUpWithError() throws {
        continueAfterFailure = false
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func testShortcutsGallery() throws {
        let app = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        try open(app, tab: ["快捷指令中心", "Gallery"])
        try scroll(app, group: "floating-shortcuts", frames: 6)
    }

    func testHealthBrowse() throws {
        let app = XCUIApplication(bundleIdentifier: "com.apple.Health")
        // 健康重新启动时会恢复上次的搜索态：标签栏已折叠成只剩「摘要」，找不到「搜索」标签，但类别页已经在屏幕上
        try open(app, tab: ["搜索", "Search"]) { app in
            app.staticTexts["健康类别"].exists || app.staticTexts["Health Categories"].exists || app.searchFields.firstMatch.exists
        }
        // 搜索页打开时可能自动弹出键盘，收起后浏览健康类别列表
        // （iOS 26 的搜索框取消可能是「关闭」图标按钮）
        if app.keyboards.firstMatch.exists {
            let cancel = ["取消", "Cancel", "关闭", "Close"].lazy
                .map { app.buttons.matching(NSPredicate(format: "label == %@", $0)).firstMatch }.first { $0.exists && $0.isHittable }
            cancel?.tap()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.0))
        }
        XCTAssertFalse(app.keyboards.firstMatch.exists, "键盘未收起，采集会被遮挡：\(app.debugDescription)")
        // 恢复的页面可能不在顶部（标签折叠时没法靠再点标签回顶），往下拖两次回到列表顶部
        for _ in 0..<2 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)))
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.5))
        XCTAssertTrue(app.staticTexts["健康类别"].exists || app.staticTexts["Health Categories"].exists, app.debugDescription)
        // 健康类别列表从页顶到底约 243 pt 行程：四次拖动累计要小于它，否则后几屏不动、记为采集缺项。
        // 每次约 40 pt（屏高 4.5–5%），覆盖门槛不变
        try scroll(app, group: "floating-health", frames: 5, strokes: [0.05, 0.045, 0.05, 0.045])
    }

    func testPhotosCollections() throws {
        let app = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        try open(app, tab: ["精选集", "Collections"])
        try scroll(app, group: "floating-photos", frames: 5)
    }

    // MARK: - 采集

    /// - Parameter alreadyOpen: 找不到标签时，用它判断目标页面是否已经在屏幕上（App 恢复了上次的状态），是就不再点标签
    private func open(_ app: XCUIApplication, tab titles: [String], relaunch: Bool = true,
                      alreadyOpen: ((XCUIApplication) -> Bool)? = nil) throws {
        if relaunch {
            app.terminate()
            app.launch()
        }
        let bar = app.tabBars.firstMatch
        // 首次打开的通知授权、引导页（「继续」「以后」）先关掉，再找标签栏
        clearOnboarding(app, until: bar)
        XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)
        var tab: XCUIElement?
        var restored = false
        for _ in 0..<3 {
            dismissAlerts()
            guard let button = titles.lazy.map({ bar.buttons[$0] }).first(where: { $0.exists }) else {
                if alreadyOpen?(app) == true { restored = true; break }
                continue
            }
            button.tap()
            tab = button
            break
        }
        if !restored { _ = try XCTUnwrap(tab, bar.debugDescription) }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.5))
        // 切换标签页后才弹出的引导（健康的通知引导：提示框压在「继续」页上）
        clearOnboarding(app, until: nil)
        // 回到列表顶部，保证每次采集从同一位置开始。健康的「搜索」标签点开后搜索框会激活、标签栏折叠成只剩「摘要」，
        // 这时页面已是刚打开的顶部，不再点（键盘由调用方收起）
        if let selected = tab, selected.exists, selected.isHittable {
            selected.tap()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.0))
        }
        // 等内容载入（快捷指令中心首次打开会显示「正在载入」）
        let deadline = Date(timeIntervalSinceNow: 30)
        while Date() < deadline, app.cells.count < 4 || app.activityIndicators.firstMatch.exists {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.0))
    }

    /// 关掉系统和 App 内的提示框、首次使用引导页。`until` 可点时提前结束；为 nil 时清到没有提示框和引导按钮为止。
    private func clearOnboarding(_ app: XCUIApplication, until bar: XCUIElement?) {
        for _ in 0..<15 {
            dismissAlerts()
            let inApp = app.alerts.firstMatch
            if inApp.waitForExistence(timeout: 1) {
                // 健康的提示框里同名按钮有两层，按标签取第一个
                (["好", "OK", "以后", "Not Now", "不允许", "Don’t Allow"].lazy
                    .map { inApp.buttons.matching(NSPredicate(format: "label == %@", $0)).firstMatch }.first { $0.exists }
                    ?? inApp.buttons.firstMatch).tap()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
                continue
            }
            let next = ["以后", "Not Now", "跳过", "Skip", "继续", "Continue", "完成", "Done", "关闭", "Close"].lazy
                .map { app.buttons.matching(NSPredicate(format: "label == %@", $0)).firstMatch }.first { $0.exists && $0.isHittable }
            if let next {
                next.tap()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
                continue
            }
            if let bar {
                if bar.waitForExistence(timeout: 2), bar.isHittable { return }
            } else {
                return
            }
        }
    }

    private func dismissAlerts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<3 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 1.5) else { return }
            let deny = ["不允许", "Don’t Allow", "Don't Allow", "以后", "Not Now", "好", "OK"].lazy
                .map { alert.buttons.matching(NSPredicate(format: "label == %@", $0)).firstMatch }.first { $0.exists }
            (deny ?? alert.buttons.firstMatch).tap()
        }
    }

    private func scroll(_ app: XCUIApplication, group: String, frames count: Int, strokes: [CGFloat]? = nil) throws {
        let strokes = strokes ?? self.strokes
        var frames: [AcceptanceCapture.Frame] = []
        for index in 0..<count {
            if index > 0 {
                drag(app, fraction: strokes[(index - 1) % strokes.count])
            }
            frames.append(try capture(app, group: group, index: index))
            try store(group, frames)
        }
    }

    private func drag(_ app: XCUIApplication, fraction: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80 - fraction))
        start.press(forDuration: 0.06, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.20)
    }

    private func capture(_ app: XCUIApplication, group: String, index: Int) throws -> AcceptanceCapture.Frame {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.6))
        let appFrame = app.frame
        let hierarchy = flatten(try app.snapshot())
        let scrollers = hierarchy.filter { [.collectionView, .table, .scrollView].contains($0.elementType) }
        let viewport = scrollers.max { $0.frame.height * $0.frame.width < $1.frame.height * $1.frame.width }?.frame ?? appFrame

        // 悬浮栏的实际位置：底部标签栏、顶部导航栏（含悬浮按钮）
        var overlays: [AcceptanceCapture.Anchor] = []
        if let tabBar = hierarchy.first(where: { $0.elementType == .tabBar }), !tabBar.frame.isEmpty {
            overlays.append(.init(key: "tabBar", minY: tabBar.frame.minY, maxY: tabBar.frame.maxY))
        }
        if let navigation = hierarchy.first(where: { $0.elementType == .navigationBar }), !navigation.frame.isEmpty {
            overlays.append(.init(key: "navigationBar", minY: navigation.frame.minY, maxY: navigation.frame.maxY))
        }
        let tabTop = overlays.first { $0.key == "tabBar" }?.minY ?? appFrame.maxY
        let navigationBottom = overlays.first { $0.key == "navigationBar" }?.maxY ?? appFrame.minY

        // 标准答案：栏以外完整可见、标签唯一的单元格和文字
        let visible = CGRect(x: appFrame.minX, y: navigationBottom + 3, width: appFrame.width,
                             height: max(0, tabTop - navigationBottom - 6))
        var seen: [String: Int] = [:]
        let candidates = hierarchy.compactMap { element -> AcceptanceCapture.Anchor? in
            guard [.cell, .staticText, .button, .image].contains(element.elementType) else { return nil }
            let rect = element.frame
            guard !rect.isEmpty, rect.height < appFrame.height / 2, rect.minY >= visible.minY,
                  rect.maxY <= visible.maxY, rect.minX >= appFrame.minX - 1, rect.maxX <= appFrame.maxX + 1
            else { return nil }
            let text = element.identifier.isEmpty ? element.label : element.identifier
            guard !text.isEmpty else { return nil }
            let key = "\(element.elementType.rawValue):\(text)"
            seen[key, default: 0] += 1
            return .init(key: key, minY: rect.minY, maxY: rect.maxY)
        }
        let anchors = candidates.filter { seen[$0.key] == 1 }

        let image = "\(group)-\(String(format: "%02d", index)).png"
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appending(path: image))
        return .init(image: image, pointsWide: appFrame.width, viewportTop: viewport.minY,
                     viewportBottom: viewport.maxY, anchors: anchors, contentOrigin: nil, overlays: overlays)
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
