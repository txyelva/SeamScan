import SharedKit
import SwiftUI

struct SourcePageView: View {
    let url: URL?
    var turnPage: ((Int) -> Void)? = nil
    @State private var loading = true
    @State private var image: CGImage?

    var body: some View {
        SourceImageScrollView(image: image, turnPage: turnPage)
            .accessibilityLabel("原扫描页")
            .overlay {
                if loading {
                    ProgressView("正在读取扫描页…")
                } else if image == nil {
                    ContentUnavailableView("无法读取扫描页", systemImage: "doc.questionmark",
                                           description: Text("请检查文库原件后重新打开文档。"))
                }
            }
            .task(id: url) {
                image = nil
                loading = url != nil
                guard let url else { return }
                let loaded = await Task.detached { try? ImageFile.loadThumbnail(url, maxPixelSize: 3200) }.value
                if !Task.isCancelled { image = loaded; loading = false }
            }
    }
}

private struct SourceImageScrollView: NSViewRepresentable {
    let image: CGImage?
    let turnPage: ((Int) -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        let view = SourceScrollView()
        view.allowsMagnification = true
        view.minMagnification = 0.1
        view.maxMagnification = 5
        view.hasVerticalScroller = true
        view.hasHorizontalScroller = true
        view.autohidesScrollers = true
        view.backgroundColor = .controlBackgroundColor
        view.documentView = NSImageView()
        return view
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        (view as? SourceScrollView)?.turnPage = turnPage
        guard let imageView = view.documentView as? NSImageView, context.coordinator.image !== image else { return }
        context.coordinator.image = image
        guard let image else { imageView.image = nil; return }
        let size = CGSize(width: image.width, height: image.height)
        imageView.frame = CGRect(origin: .zero, size: size)
        imageView.image = NSImage(cgImage: image, size: size)
        view.magnification = max(view.minMagnification, min(1, view.contentSize.width / size.width,
                                                           view.contentSize.height / size.height))
        let clip = view.contentView
        let top = view.documentView?.isFlipped == true ? 0 : max(0, size.height - clip.bounds.height)
        clip.scroll(to: CGPoint(x: 0, y: top))
        view.reflectScrolledClipView(clip)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var image: CGImage? }
}

/// Keep panning the current scan until its edge. A deliberate vertical gesture at
/// that edge turns the source and PDF together.
private final class SourceScrollView: NSScrollView {
    var turnPage: ((Int) -> Void)?
    private var edgeTravel: CGFloat = 0
    private var turned = false

    override func scrollWheel(with event: NSEvent) {
        guard let turnPage, event.momentumPhase.isEmpty,
              abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
              let documentView else {
            super.scrollWheel(with: event)
            return
        }
        if event.phase == .began || event.phase.isEmpty {
            edgeTravel = 0
            turned = false
        }
        let visible = documentVisibleRect
        let direction = event.scrollingDeltaY < 0 ? 1 : -1
        let atTop = documentView.isFlipped
            ? visible.minY <= documentView.bounds.minY + 1 : visible.maxY >= documentView.bounds.maxY - 1
        let atBottom = documentView.isFlipped
            ? visible.maxY >= documentView.bounds.maxY - 1 : visible.minY <= documentView.bounds.minY + 1
        if (direction == 1 ? atBottom : atTop), !turned {
            edgeTravel += abs(event.scrollingDeltaY)
            if edgeTravel >= (event.hasPreciseScrollingDeltas ? 45 : 1) {
                turned = true
                turnPage(direction)
            }
        } else if !turned {
            edgeTravel = 0
        }
        super.scrollWheel(with: event)
    }
}
