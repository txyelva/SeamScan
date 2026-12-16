import ImageIO
import SharedKit
import UIKit
import UniformTypeIdentifiers

/// 图片逐张落盘，完成后从主 App 的待编辑列表继续。
final class ShareViewController: UIViewController {
    private let message = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let close = UIButton(type: .system)
    private var importing: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        message.text = "正在接收截图…"
        message.textAlignment = .center
        message.numberOfLines = 0
        message.font = .preferredFont(forTextStyle: .headline)
        message.adjustsFontForContentSizeCategory = true
        progress.accessibilityLabel = "接收进度"

        close.setTitle("取消", for: .normal)
        close.addAction(UIAction { [weak self] _ in
            self?.importing?.cancel()
            self?.extensionContext?.completeRequest(returningItems: nil)
        }, for: .touchUpInside)
        let content = UIStackView(arrangedSubviews: [message, progress, close])
        content.axis = .vertical
        content.spacing = 20
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
            content.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        importing = Task { await receiveImages() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        importing?.cancel()
    }

    private func receiveImages() async {
        let providers = (extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? [])
            .flatMap { $0.attachments ?? [] }
            .filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        do {
            guard (1...300).contains(providers.count) else { throw ShareIssue.imageCount }
            let inbox = try InboxStore.shared()
            let draft = try inbox.begin()
            var published = false
            defer { if !published { inbox.discard(draft) } }

            var names: [String] = []
            for (index, provider) in providers.enumerated() {
                try Task.checkCancellation()
                let name = String(format: "image-%03d", index + 1)
                let destination = draft.directory.appending(path: name)
                try await Self.copyImage(from: provider, to: destination)
                names.append(name)
                progress.progress = Float(index + 1) / Float(providers.count)
            }
            try Task.checkCancellation()
            try inbox.publish(draft, manifest: InboxManifest(kind: .screenshots, imageFileNames: names))
            published = true
            message.text = "已加入 \(names.count) 张图片。打开主 App，在「长图」中继续编辑。"
            close.setTitle("完成", for: .normal)
        } catch is CancellationError {
            return
        } catch {
            if let issue = error as? InboxStore.Issue, case .sharedContainerUnavailable = issue {
                message.text = "无法接收共享图片。请打开主 App，在「长图」中选择「选截图拼接」。"
            } else {
                message.text = (error as? LocalizedError)?.errorDescription
                    ?? "无法接收全部图片。请先在相册打开原图，再重新分享。"
            }
            close.setTitle("关闭", for: .normal)
        }
        progress.isHidden = true
    }

    private static func copyImage(from provider: NSItemProvider, to destination: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { @Sendable url, _ in
                do {
                    guard let url,
                          let image = CGImageSourceCreateWithURL(url as CFURL, nil),
                          CGImageSourceGetCount(image) > 0
                    else { throw ShareIssue.imageUnavailable }
                    // 系统临时文件只在此回调中可读。
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    nonisolated private enum ShareIssue: LocalizedError {
        case imageCount, imageUnavailable

        var errorDescription: String? {
            switch self {
            case .imageCount: "请选择 1 到 300 张截图后再分享。"
            case .imageUnavailable: "无法读取其中一张图片。请确认原图已下载到本机。"
            }
        }
    }
}
