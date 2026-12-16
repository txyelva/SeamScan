import ScanSewAppCore
import Observation
import PDFKit
import ScanKit
import SwiftUI

struct DocumentModePicker: View {
    @Binding var selection: DocumentReadingMode
    let modes: [DocumentReadingMode]

    var body: some View {
        Picker("文档内容", selection: $selection) {
            ForEach(modes, id: \.self) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("document.readingMode")
        .padding(5)
        .glassBar(cornerRadius: 14)
        .frame(maxWidth: 420)
        .padding(.horizontal)
        .padding(.top, 6)
    }
}

@propertyWrapper
struct EbookTypography: DynamicProperty {
    @AppStorage("ebook.paper") private var paper = ReflowStyle.Paper.warm
    var wrappedValue: ReflowStyle {
        get { .init(paper: paper) }
        nonmutating set { paper = newValue.paper }
    }

    var projectedValue: Binding<ReflowStyle> {
        Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
    }
}

struct EbookTypographyBar: View {
    @Binding var style: ReflowStyle

    var body: some View {
        Menu {
            Picker("外观", selection: $style.paper) {
                Text("书纸暖白").tag(ReflowStyle.Paper.warm)
                Text("经典纯白").tag(ReflowStyle.Paper.white)
                Text("无衬线").tag(ReflowStyle.Paper.modern)
            }
        } label: {
            Label(paperTitle, systemImage: "book")
                .frame(minHeight: 36)
                .padding(.horizontal, 14)
        }
        .accessibilityIdentifier("ebook.paper")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(SilkTheme.ink)
        .glassBar(cornerRadius: 18)
    }

    private var paperTitle: String {
        switch style.paper {
        case .warm: "书纸"
        case .white: "纯白"
        case .modern: "无衬线"
        }
    }

}

struct EbookPreviewView<Key: Equatable & Sendable>: View {
    let preview: EbookPreviewModel<Key>
    let key: Key
    @Binding var style: ReflowStyle
    var disablesTypography = false
    var showsTypography = true
    var onSourcePage: ((Int) -> Void)?
    var comparisonImage: UIImage?
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            if showsTypography {
                EbookTypographyBar(style: $style)
                    .disabled(disablesTypography)
            }
            if let artifact = preview.displayResult(for: key) {
                EbookPDFView(artifact: artifact, onSourcePage: onSourcePage, comparisonImage: comparisonImage)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("电子书预览")
                    .accessibilityIdentifier("ebook.pdf")
                    .overlay(alignment: .bottom) {
                        if preview.progress != nil {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("正在更新排版")
                            }
                            .font(.footnote)
                            .padding(10)
                            .glassBar(cornerRadius: 14)
                            .padding(.bottom, 8)
                        } else if preview.failed || preview.cancelled {
                            Button("重试排版", action: retry)
                                .buttonStyle(SilkAction())
                                .padding(.bottom, 8)
                        }
                    }
            } else if let progress = preview.progress {
                VStack(spacing: 16) {
                    progressView(progress)
                    Button("取消生成", action: preview.cancel)
                        .buttonStyle(SilkAction())
                }
                .frame(maxWidth: 340)
                .padding()
                .paperCard()
                .padding()
                .frame(maxHeight: .infinity)
            } else if preview.failed || preview.cancelled {
                ContentUnavailableView {
                    Label(preview.failed ? "无法生成电子书" : "已取消生成", systemImage: "book.closed")
                } actions: {
                    Button("重新生成", action: retry)
                        .buttonStyle(SilkAction())
                }
            } else {
                ProgressView("正在准备页面…")
                    .frame(maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func progressView(_ progress: EbookProgress) -> some View {
        switch progress {
        case let .preparing(completed, total):
            ProgressView(value: Double(completed), total: Double(total)) {
                Text("正在准备 \(completed) / \(total) 页")
            }
        case let .reflow(.reading(completed, total)):
            ProgressView(value: Double(completed), total: Double(total)) {
                Text("已处理 \(completed) / \(total) 页")
            }
        case .reflow(.writingPDF):
            ProgressView("正在生成 PDF…")
        }
    }
}

struct EbookPDFView: UIViewRepresentable {
    @Environment(\.colorScheme) private var scheme
    let artifact: EbookArtifact
    var onSourcePage: ((Int) -> Void)?
    var comparisonImage: UIImage?

    final class Coordinator: NSObject {
        var artifact: EbookArtifact?
        var onSourcePage: ((Int) -> Void)?
        let comparisonMask = UIView()
        let comparisonPage = UIImageView()

        func compare(in view: PDFView, image: UIImage?) {
            guard let image, let page = view.currentPage else {
                comparisonMask.isHidden = true
                comparisonPage.image = nil
                return
            }
            if comparisonMask.superview == nil {
                comparisonMask.isUserInteractionEnabled = false
                comparisonMask.clipsToBounds = true
                comparisonMask.addSubview(comparisonPage)
                comparisonPage.contentMode = .scaleToFill
                view.addSubview(comparisonMask)
            }
            comparisonMask.backgroundColor = view.backgroundColor
            comparisonMask.frame = view.bounds
            comparisonPage.frame = view.convert(page.bounds(for: .mediaBox), from: page)
            comparisonPage.image = image
            comparisonMask.isHidden = false
            view.bringSubviewToFront(comparisonMask)
        }

        @objc func pageChanged(_ notification: Notification) {
            guard let view = notification.object as? PDFView else { return }
            report(view)
        }

        func report(_ view: PDFView) {
            guard let page = view.currentPage, let index = view.document?.index(for: page),
                  let source = artifact?.pageRanges.firstIndex(where: { $0.contains(index + 1) }) else { return }
            // PDFKit can send page notifications during a SwiftUI update.
            let callback = onSourcePage
            Task { @MainActor in callback?(source) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged(_:)),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.onSourcePage = onSourcePage
        if context.coordinator.artifact?.id != artifact.id {
            let previous = context.coordinator.artifact
            let oldIndex = view.currentPage.flatMap { view.document?.index(for: $0) }
            let nextDocument = PDFDocument(url: artifact.url)
            view.document = nextDocument
            view.autoScales = true
            if let oldIndex, let previous,
               let source = previous.pageRanges.firstIndex(where: { $0.contains(oldIndex + 1) }),
               artifact.pageRanges.indices.contains(source) {
                let newRange = artifact.pageRanges[source]
                let pageOffset = oldIndex + 1 - previous.pageRanges[source].lowerBound
                if let page = nextDocument?.page(at: min(newRange.lowerBound + pageOffset, newRange.upperBound) - 1) {
                    view.go(to: page)
                }
            }
            context.coordinator.artifact = artifact
            context.coordinator.report(view)
        }
        view.backgroundColor = UIColor(resource: .silkPaper).resolvedColor(
            with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        )
        context.coordinator.compare(in: view, image: comparisonImage)
    }
}
