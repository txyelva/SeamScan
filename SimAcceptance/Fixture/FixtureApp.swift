import UIKit

@main
final class FixtureApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = ListFixture()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}

/// 专用验收列表，使用真实的 UIKit 滚动和回弹。
private final class ListFixture: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let table = UITableView(frame: .zero, style: .plain)
    private let heading = UILabel()
    private var maxBottomOvershoot: CGFloat = 0
    private let items = ["已阅读 · 会议提醒", "好的，收到。", "请在下午确认安排。", "已阅读 · 会议提醒", "好的，收到。"]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        heading.text = "消息列表"
        heading.font = .boldSystemFont(ofSize: 24)
        heading.accessibilityIdentifier = "scroll-position"
        heading.isAccessibilityElement = true

        let tools = UIStackView(arrangedSubviews: [
            heading, button("少量重叠", action: #selector(shortOverlap)), button("到底", action: #selector(goToBottom)),
        ])
        tools.axis = .horizontal
        tools.spacing = 16
        tools.alignment = .center

        table.dataSource = self
        table.delegate = self
        table.rowHeight = 54
        table.alwaysBounceVertical = true
        table.contentInsetAdjustmentBehavior = .never
        table.accessibilityIdentifier = "message-list"

        for subview in [tools, table] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            tools.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tools.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            tools.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            tools.heightAnchor.constraint(equalToConstant: 52),
            table.topAnchor.constraint(equalTo: tools.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        scrollViewDidScroll(table)
    }

    private func button(_ title: String, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    @objc private func shortOverlap() {
        table.setContentOffset(CGPoint(x: 0, y: table.bounds.height - 8), animated: false)
    }

    @objc private func goToBottom() {
        maxBottomOvershoot = 0
        table.setContentOffset(CGPoint(x: 0, y: table.contentSize.height - table.bounds.height), animated: false)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let bottom = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        maxBottomOvershoot = max(maxBottomOvershoot, scrollView.contentOffset.y - bottom)
        heading.accessibilityValue = "\(Double(scrollView.contentOffset.y))|\(Double(maxBottomOvershoot))"
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 120 }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "message") ??
            UITableViewCell(style: .subtitle, reuseIdentifier: "message")
        let row = indexPath.row
        cell.textLabel?.text = items[row % items.count]
        cell.detailTextLabel?.text = row.isMultiple(of: 11) ? "星期\(row % 7 + 1)" : "上午 9:30"
        cell.accessibilityIdentifier = "message-\(row)"
        return cell
    }
}
