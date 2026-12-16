import ScanSewAppCore
import LibraryKit
import ScanKit
import SwiftUI

struct ScanReviewView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: ScanReviewModel
    @State private var manualSplitPage: ScanReviewModel.DraftPage?
    @State private var cropPage: ScanReviewModel.DraftPage?
    @State private var mode: DocumentReadingMode = .pages
    @EbookTypography private var ebookStyle: ReflowStyle
    @State private var savedForAI: ScanDocument?
    @State private var ebookShare: EbookArtifact?
    @State private var ebook = EbookPreviewModel<ScanReviewModel.EbookKey>()
    /// 演示：进入审片后直接打开裁边（模拟器截图验收用，只在调试版的演示启动参数下生效）
    private var opensCropOnAppear: Bool {
        #if DEBUG
        CameraDemo.isEnabled && CameraDemo.opensReviewCrop
        #else
        false
        #endif
    }

    var body: some View {
        VStack(spacing: 12) {
            DocumentModePicker(selection: $mode, modes: DocumentReadingMode.reviewModes)

            if mode == .ebook {
                Button("保存并 AI 生成 PDF", systemImage: "sparkles") {
                    let artifact = ebook.displayResult(for: model.ebookKey)
                    ebook.stop()
                    Task {
                        if !(await model.save(to: environment.library, enhancer: environment.enhancer,
                                              ocr: environment.ocr, ebook: artifact,
                                              onSaved: { savedForAI = $0 })) {
                            mode = .pages
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(SilkTheme.actionFill)
                .disabled(!model.didDetectBookSpreads || model.pages.isEmpty)
                .accessibilityIdentifier("ai.review.restore")
                EbookPreviewView(preview: ebook, key: model.ebookKey, style: $ebookStyle, retry: generateEbook)
            } else {
                if model.pages.count > 1 { filmstrip }
                TabView(selection: $model.currentIndex) {
                    ForEach(Array(model.pages.enumerated()), id: \.element.id) { index, page in
                        ScanPagePreview(page: page, model: model, enhancer: environment.enhancer)
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }

            if let message = model.errorMessage ?? model.notice {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(SilkTheme.secondary)
                    .padding(.horizontal)
                    .accessibilityIdentifier("scan.message")
            }

            if mode == .pages, model.pages.indices.contains(model.currentIndex) {
                VStack(spacing: 8) {
                    filterStrip
                    Divider().overlay(SilkTheme.line)
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            pageTools
                            pageOrderMenu
                            Button("删除此页", systemImage: "trash") { model.deletePage(at: model.currentIndex) }
                                .labelStyle(.iconOnly)
                                .disabled(model.pages.count <= 1)
                        }
                        .buttonStyle(.bordered)
                        .font(SilkTheme.tool)
                        .controlSize(.large)
                        .padding(.horizontal, 8)
                    }
                    .scrollIndicators(.hidden)
                }
                .padding(.vertical, SilkTheme.rhythm)
                .glassBar()
                .padding(.horizontal, 12)
            }
        }
        .padding(.bottom, 8)
        .foregroundStyle(SilkTheme.ink)
        .background(SilkTheme.paper.ignoresSafeArea())
        .disabled(model.isSaving || model.isSplitting)
        .overlay {
            if model.isSaving || model.isSplitting {
                ProgressView(model.isSaving ? "正在保存扫描…" : "正在查找书脊…")
                    .padding()
                    .background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
        }
        .interactiveDismissDisabled(model.isSaving || model.isSplitting)
        .navigationTitle(mode == .ebook ? "扫描审片" : "第 \(model.currentIndex + 1) / \(model.pages.count) 页")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.detectBookSpreads()
            #if DEBUG
            if CameraDemo.isEnabled, CameraDemo.opensPolishReview, model.pages.indices.contains(model.currentIndex) {
                if CameraDemo.polishOff {
                    model.setEdgeCleanup(false, forPageAt: model.currentIndex)
                    model.setStraighten(false, forPageAt: model.currentIndex)
                }
                if CameraDemo.appliesPolishToAll { model.applyPolishToAllPages(from: model.currentIndex) }
            }
            #endif
            if opensCropOnAppear, model.pages.indices.contains(model.currentIndex),
               model.pages[model.currentIndex].canEditCrop {
                // 等审片页自己的弹出动画结束再叠一层
                try? await Task.sleep(for: .milliseconds(700))
                cropPage = model.pages[model.currentIndex]
            }
        }
        .onChange(of: mode) { _, selection in
            if selection == .ebook { generateEbook() } else { ebook.stop() }
        }
        .onChange(of: model.ebookKey) { _, key in
            ebook.updateKey(key, style: ebookStyle)
            if mode == .ebook { generateEbook() }
        }
        .onChange(of: ebookStyle) {
            if mode == .ebook { generateEbook() }
        }
        .onDisappear { ebook.stop() }
        .fullScreenCover(item: $savedForAI, onDismiss: { dismiss() }) { document in
            NavigationStack {
                DocumentDetailView(document: document, startsAIRestore: true)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { savedForAI = nil }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
            }
        }
        .sheet(item: $ebookShare) { artifact in
            ReflowShareSheet(urls: [artifact.url]) { ebookShare = nil }
        }
        .sheet(item: $manualSplitPage) { page in
            NavigationStack {
                ScanBookSplitView(page: page, model: model)
            }
        }
        .sheet(item: $cropPage) { page in
            NavigationStack {
                ScanCropEditorView(page: page, model: model)
            }
            .environment(\.colorScheme, .dark)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("放弃", role: .destructive) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ToolbarItemGroup(placement: .confirmationAction) {
                if mode == .ebook {
                    Button("分享电子书 PDF", systemImage: "square.and.arrow.up") {
                        ebookShare = ebook.result(for: model.ebookKey, style: ebookStyle)
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("ebook.share")
                    .disabled(ebook.result(for: model.ebookKey, style: ebookStyle) == nil)
                }
                Button("保存") {
                    let artifact = ebook.displayResult(for: model.ebookKey)
                    ebook.stop()
                    Task {
                        if await model.save(to: environment.library, enhancer: environment.enhancer,
                                            ocr: environment.ocr, ebook: artifact) {
                            dismiss()
                        } else {
                            mode = .pages
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(SilkTheme.guide)
                .foregroundStyle(SilkTheme.darkroom)
                .disabled(model.isSaving || !model.didDetectBookSpreads || model.pages.isEmpty)
            }
        }
    }

    private func generateEbook() {
        guard !model.pages.isEmpty else { return }
        ebook.start(for: model.ebookKey, style: ebookStyle, title: "扫描预览",
                    initialProgress: .preparing(completed: 0, total: model.pages.count)) { report in
            try await model.prepareEbook(enhancer: environment.enhancer, progress: report)
        }
    }

    @ViewBuilder
    private var pageTools: some View {
        let page = model.pages[model.currentIndex]
        let processing = page.processing
        let index = model.currentIndex
        // 开关：亮起 = 这一页正在用；「原图」滤镜不做任何修整
        Toggle("去手指·净边", isOn: Binding(
            get: { processing.shouldClearEdges },
            set: { model.setEdgeCleanup($0, forPageAt: index) }
        ))
        .toggleStyle(PolishToggleStyle())
        .disabled(processing.filter == .original)
        .accessibilityHint("补掉贴边的手指、床单角和暗边，裁掉邻页残边")
        .accessibilityIdentifier("scan.edgeCleanup")

        Toggle("自动摆正", isOn: Binding(
            get: { processing.shouldStraighten },
            set: { model.setStraighten($0, forPageAt: index) }
        ))
        .toggleStyle(PolishToggleStyle())
        .disabled(processing.filter == .original)
        .accessibilityHint("按文字行和纸边转正、拉正透视")
        .accessibilityIdentifier("scan.straighten")

        Toggle("统一开本", isOn: Binding(
            get: { model.usesUnifiedBookLayout(for: page) },
            set: { model.setUnifiedBookLayout($0) }
        ))
        .toggleStyle(PolishToggleStyle())
        .disabled(processing.filter == .original)
        .accessibilityHint("将文档里的扫描页排到同一书页比例。关闭后保留各页比例。")
        .accessibilityIdentifier("scan.unifiedBookLayout")

        if model.pages.count > 1 {
            Button("应用到全部页", systemImage: "square.stack") { model.applyPolishToAllPages(from: index) }
                .buttonStyle(.bordered)
                .disabled(processing.filter == .original)
                .accessibilityHint("把这一页的去手指·净边和自动摆正设置用到所有页")
                .accessibilityIdentifier("scan.applyPolishToAll")
        }

        if page.canEditCrop {
            Button("裁边", systemImage: "crop") { cropPage = page }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("scan.crop")
        }

        if model.canSplitCurrentPage {
            Menu("书籍模式", systemImage: "book.pages") {
                Button("自动拆分跨页", systemImage: "rectangle.split.2x1") {
                    Task { await model.splitCurrentPageAutomatically() }
                }
                Button("手动拆分跨页", systemImage: "slider.horizontal.3") {
                    manualSplitPage = page
                }
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("scan.bookMode")
        } else if model.canJoinCurrentSpread {
            Button("还原跨页", systemImage: "arrow.uturn.backward") { model.joinCurrentSpread() }
                .buttonStyle(.bordered)
        }
    }

    private var pageOrderMenu: some View {
        Menu("调整页序", systemImage: "arrow.up.arrow.down") {
            Button("向前移", systemImage: "arrow.up") { model.moveCurrentPage(by: -1) }
                .disabled(model.currentIndex == 0)
            Button("向后移", systemImage: "arrow.down") { model.moveCurrentPage(by: 1) }
                .disabled(model.currentIndex >= model.pages.count - 1)
        }
        .disabled(model.pages.count < 2)
    }

    private var filterStrip: some View {
        let filter = model.pages[model.currentIndex].processing.filter
        return ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(ScanFilter.allCases) { option in
                    Button {
                        model.setFilter(option, forPageAt: model.currentIndex)
                    } label: {
                        Text(option.displayName)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .foregroundStyle(filter == option ? Color.white : SilkTheme.ink)
                            .background(filter == option ? SilkTheme.actionFill : .clear, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(filter == option ? .isSelected : [])
                }
            }
            .padding(.horizontal, 8)
        }
        .scrollIndicators(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("滤镜")
    }

    private var filmstrip: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(model.pages.enumerated()), id: \.element.id) { index, page in
                        Button { model.currentIndex = index } label: {
                            ReviewThumbnail(page: page, model: model, number: index + 1,
                                            selected: index == model.currentIndex)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("第 \(index + 1) 页")
                        .accessibilityAddTraits(index == model.currentIndex ? .isSelected : [])
                        .id(index)
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 62)
            .scrollIndicators(.hidden)
            .onChange(of: model.currentIndex, initial: true) { _, index in
                scroll.scrollTo(index, anchor: .center)
            }
        }
    }
}

private struct ReviewThumbnail: View {
    let page: ScanReviewModel.DraftPage
    let model: ScanReviewModel
    let number: Int
    let selected: Bool
    @State private var image: UIImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(SilkTheme.inset)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().padding(3)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Text(number, format: .number)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(SilkTheme.card, in: .capsule)
                    .padding(3)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(selected ? SilkTheme.accent : SilkTheme.line, lineWidth: selected ? 2 : 1)
            }
            .frame(width: selected ? 54 : 46, height: 60)
            .task(id: ThumbnailKey(id: page.id, quad: page.quad)) {
                let thumbnail = try? await model.thumbnail(for: page)
                if !Task.isCancelled { image = thumbnail }
            }
    }
}

private struct ScanBookSplitView: View {
    @Environment(\.dismiss) private var dismiss
    let page: ScanReviewModel.DraftPage
    let model: ScanReviewModel
    @State private var source: UIImage?
    @State private var position = 0.5
    @State private var failed = false

    var body: some View {
        VStack(spacing: 20) {
            if let source {
                GeometryReader { geometry in
                    let scale = min(geometry.size.width / source.size.width, geometry.size.height / source.size.height)
                    let width = source.size.width * scale
                    let height = source.size.height * scale
                    Image(uiImage: source)
                        .resizable()
                        .frame(width: width, height: height)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(.tint)
                                .frame(width: 3, height: height)
                                .offset(x: width * CGFloat(position) - 1.5)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("待拆分的跨页照片")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("把分割线移到书脊")
                    Slider(value: $position, in: 0.10...0.90, step: 0.01)
                        .accessibilityLabel("分割线位置")
                        .accessibilityValue(position.formatted(.percent.precision(.fractionLength(0))))
                }
                .padding(.bottom)
            } else if failed {
                ContentUnavailableView("无法读取跨页", systemImage: "exclamationmark.triangle",
                                       description: Text("请重新扫描或从相册导入。"))
            } else {
                ProgressView("正在读取跨页…")
                    .frame(maxHeight: .infinity)
            }
        }
        .padding()
        .background(SilkTheme.paper.ignoresSafeArea())
        .navigationTitle("手动拆分跨页")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("拆成两页") {
                    model.splitCurrentPageManually(page, at: position)
                    dismiss()
                }
                .disabled(source == nil)
            }
        }
        .task(id: page.id) {
            do {
                let image = try await model.sourcePreview(for: page)
                try Task.checkCancellation()
                source = image
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private struct ScanPagePreview: View {
    let page: ScanReviewModel.DraftPage
    let model: ScanReviewModel
    let enhancer: any ImageEnhancing
    @State private var preview: (image: UIImage, needsRetake: Bool)?
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                ContentUnavailableView("无法预览此页", systemImage: "exclamationmark.triangle",
                                       description: Text("请选择其他滤镜，或重新扫描这一页。"))
            } else if let preview {
                VStack(spacing: 4) {
                    Image(uiImage: preview.image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(.rect(cornerRadius: 10))
                        .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
                        .padding(.horizontal, 12)
                    if preview.needsRetake {
                        Label("手指压住了正文，建议重拍这一页。", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal)
                    }
                }
            } else {
                ProgressView(page.processing.polishOptions == nil ? "正在处理图像…" : "正在摆正、清理页边…")
            }
        }
        .task(id: PreviewKey(processing: page.processing, quad: page.quad, unifies: model.usesUnifiedBookLayout(for: page))) {
            failed = false
            preview = nil
            do {
                let result = try await model.preview(for: page, using: enhancer)
                try Task.checkCancellation()
                preview = result
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
        .onDisappear { preview = nil }
    }
}

/// 审片页的修整开关：开 = 强调色底 + 勾，关 = 普通描边按钮 + 空圈，一眼看出这一页用没用
private struct PolishToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                configuration.label
            }
            .font(SilkTheme.tool)
            .padding(.horizontal, 12)
            .frame(minHeight: SilkTheme.hitSize)
            .foregroundStyle(configuration.isOn ? SilkTheme.accent : SilkTheme.ink)
            .background(configuration.isOn ? SilkTheme.tintWash : .clear, in: .capsule)
            .overlay { Capsule().strokeBorder(configuration.isOn ? SilkTheme.accent.opacity(0.36) : SilkTheme.line) }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
        .accessibilityValue(configuration.isOn ? "开" : "关")
    }
}

private struct PreviewKey: Equatable {
    let processing: ScanReviewModel.DraftPage.Processing
    let quad: DocumentQuad?
    let unifies: Bool
}

private struct ThumbnailKey: Equatable {
    let id: UUID
    let quad: DocumentQuad?
}
