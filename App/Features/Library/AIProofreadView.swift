import ScanSewAppCore
import ScanKit
import SwiftUI
import UIKit

struct AIProofreadView: View {
    @Environment(\.dismiss) private var dismiss
    let sources: [ScanExportPage]
    let save: ([AIRestoredPage?]) async throws -> Void

    @State private var proofread: ProofreadModel
    private var pages: [AIRestoredPage?] { proofread.pages }
    private var index: Int { proofread.index }
    private var changed: Bool { proofread.changed }
    @State private var saving = false
    @State private var error: String?
    @State private var confirmDiscard = false

    init(sources: [ScanExportPage], pages: [AIRestoredPage?], index: Int,
         save: @escaping ([AIRestoredPage?]) async throws -> Void) {
        self.sources = sources
        _proofread = State(initialValue: ProofreadModel(pages: pages, index: index))
        self.save = save
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    Picker("扫描页", selection: $proofread.index) {
                        ForEach(sources.indices, id: \.self) { Text("第 \($0 + 1) 页").tag($0) }
                    }
                    .padding(.vertical, 2)
                    .accessibilityIdentifier("ai.proofread.page")
                    ZoomableScanPage(url: sources[index].imageURL)
                        .frame(height: max(90, geometry.size.height * 0.39))
                    Divider()
                    if pages.indices.contains(index), let html = pages[index]?.html {
                        segmentList(html, on: index).id(index)
                    } else if pages.indices.contains(index), pages[index]?.isArtwork == true {
                        ContentUnavailableView("这页保留原图", systemImage: "photo",
                                               description: Text("满版封面和无文字页按原扫描嵌入，无需校对。"))
                    } else if pages.indices.contains(index), let page = pages[index]?.replica {
                        lineList(page, on: index).id(index)
                    } else {
                        ContentUnavailableView("这页尚未还原", systemImage: "doc.text.magnifyingglass")
                    }
                }
            }
            .navigationTitle("校对原图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { if changed { confirmDiscard = true } else { dismiss() } }
                        .keyboardShortcut(.cancelAction)
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "正在保存…" : "完成校对", action: finish)
                        .disabled(saving)
                        .accessibilityIdentifier("ai.proofread.save")
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(changed || saving)
            .confirmationDialog("放弃本次校对修改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) { dismiss() }
            }
            .alert("无法保存校对", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private func segmentList(_ page: AIHTMLPage, on pageIndex: Int) -> some View {
        List {
            Section {
                ForEach(page.segments) { segment in
                    let value = Binding(
                        get: { pages[pageIndex]?.html?.segments.first { $0.id == segment.id }?.text ?? segment.text },
                        set: { proofread.replaceSegment(segment.id, with: $0, on: pageIndex) }
                    )
                    VStack(alignment: .leading, spacing: 5) {
                        Text(Self.label(for: segment.tag))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(Self.label(for: segment.tag), text: value, axis: .vertical)
                            .font(segment.tag.hasPrefix("h") ? .body.weight(.semibold) : .body)
                            .accessibilityIdentifier("ai.proofread.segment.\(segment.id)")
                            .autocorrectionDisabled()
                    }
                }
            } header: {
                Text("段落校对")
            } footer: {
                Text("修改只在本机重排这一页，不会再次请求模型。排版、表格结构和插图保持不变。")
            }
        }
        .accessibilityIdentifier("ai.proofread.lines")
    }

    private static func label(for tag: String) -> String {
        switch tag {
        case "h1", "h2", "h3", "h4", "h5", "h6": "标题"
        case "li", "dt", "dd": "列表"
        case "td", "th": "表格"
        case "blockquote": "引文"
        case "figcaption", "caption": "图注"
        case "header", "footer": "页眉页脚"
        default: "段落"
        }
    }

    private func lineList(_ page: ReplicaPage, on pageIndex: Int) -> some View {
        List {
            Section {
                ForEach(page.lines) { line in
                    let row = line.id - 1
                    let value = Binding(
                        get: { pages[pageIndex]?.replica?.lines[row].text ?? line.text },
                        set: { proofread.replaceLine(row, with: $0, on: pageIndex) }
                    )
                    VStack(alignment: .leading, spacing: 5) {
                        Text("第 \(line.id) 行")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        TextField("第 \(line.id) 行文字", text: value, axis: .vertical)
                            .accessibilityIdentifier("ai.proofread.line.\(line.id)")
                            .autocorrectionDisabled()
                        if !line.accepts(value.wrappedValue) {
                            Text("请输入 \(line.acceptedLength.lowerBound)–\(line.acceptedLength.upperBound) 字，保持单行。")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }
            } header: {
                Text("逐行校对")
            } footer: {
                Text("每行对应原书的一个物理行。可补字、删字或改标点，请保留原书的换行位置。")
            }
        }
        .accessibilityIdentifier("ai.proofread.lines")
    }

    private func finish() {
        if let invalid = proofread.firstInvalidPage {
            proofread.index = invalid
            error = "第 \(invalid + 1) 页有超出字数范围、空白或换行的文字。请检查标记的行。"
            return
        }
        saving = true
        Task {
            defer { saving = false }
            do {
                if changed { try await save(pages) }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct ZoomableScanPage: View {
    let url: URL
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image { ScanPageScrollView(image: image).id(url) }
            else if failed { ContentUnavailableView("无法读取原扫描页", systemImage: "photo") }
            else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SilkTheme.paper)
        .accessibilityLabel("原扫描页，支持缩放")
        .task(id: url) {
            image = nil
            failed = false
            let loaded = await Task.detached { UIImage(contentsOfFile: url.path(percentEncoded: false)) }.value
            if !Task.isCancelled {
                image = loaded
                failed = loaded == nil
            }
        }
    }
}

private struct ScanPageScrollView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomScrollView {
        ZoomScrollView(image: image)
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {}

    final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
        let picture: UIImageView
        private var layoutSize = CGSize.zero

        init(image: UIImage) {
            picture = UIImageView(image: image)
            super.init(frame: .zero)
            maximumZoomScale = 6
            minimumZoomScale = 1
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            delegate = self
            picture.contentMode = .scaleAspectFit
            addSubview(picture)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != layoutSize, let size = picture.image?.size, size.width > 0, size.height > 0 {
                layoutSize = bounds.size
                let scale = min(bounds.width / size.width, bounds.height / size.height)
                setZoomScale(1, animated: false)
                picture.frame = CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
                contentSize = picture.frame.size
            }
            centerPicture()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPicture() }

        private func centerPicture() {
            let x = max(0, (bounds.width - contentSize.width) / 2)
            let y = max(0, (bounds.height - contentSize.height) / 2)
            let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
            if contentInset != inset { contentInset = inset }
        }
    }
}
