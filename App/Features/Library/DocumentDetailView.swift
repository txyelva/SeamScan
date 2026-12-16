import ScanSewAppCore
import LibraryKit
import ScanKit
import SharedKit
import SwiftUI
import UIKit

struct DocumentDetailView: View {
    @Environment(AppEnvironment.self) private var environment
    let document: ScanDocument
    var query = ""
    var startsAIRestore = false
    @State private var detail = DocumentDetailModel()
    private var mode: DocumentReadingMode { get { detail.mode } nonmutating set { detail.mode = newValue } }
    private var ebook: EbookPreviewModel<EbookKey> { detail.ebook }
    @EbookTypography private var ebookStyle: ReflowStyle
    @State private var ebookShare: EbookArtifact?
    @State private var exporting = false
    @State private var reflowTask: Task<Void, Never>?
    @State private var reflowProgress: ReflowProgress?
    @State private var cancellingReflow = false
    @State private var directlyShareExport = false
    @State private var shareFiles: ScanExportFiles?
    @State private var shareFolder: URL?
    @State private var exportMessage: String?
    @State private var showAIFailures = false
    @State private var failureRetrySelection: AIPageSelection?
    private var restoration: AIRestoration { detail.restoration }
    private var useAI: Bool { get { detail.useAI } nonmutating set { detail.useAI = newValue } }
    private var useAIText: Bool { get { detail.useAIText } nonmutating set { detail.useAIText = newValue } }
    @State private var missingVision: VisionProvider?
    @State private var providerToEdit: VisionProvider?
    @State private var showAISettings = false
    @State private var showProofreading = false
    @State private var plannedPages: AIPageSelection?
    private var sourceIndex: Int { get { detail.sourceIndex } nonmutating set { detail.sourceIndex = newValue } }
    @State private var holdingSource = false
    @State private var accessibleSource = false
    @State private var sourceImage: UIImage?
    @State private var loadedSource: URL?

    private struct AIPageSelection: Identifiable {
        let id = UUID()
        let indices: Set<Int>
        let rerun: Bool
    }

    private var hasText: Bool { !document.fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let key = ebookKey
        VStack(spacing: 8) {
            DocumentModePicker(selection: $detail.mode, modes: DocumentReadingMode.libraryModes)
                .disabled(exporting)

            switch mode {
            case .text:
                textControlBar
                textContent
            case .ebook:
                if key.isEmpty {
                    ContentUnavailableView("没有页面", systemImage: "book.closed")
                } else {
                    ebookControlBar
                    ebookContent(key)
                    ebookFooter
                }
            case .pages:
                TabView {
                    ForEach(document.orderedPages) { page in
                        PageImageView(url: environment.library.url(forRelativePath: page.processedImagePath ?? page.originalImagePath))
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
            }
        }
        .foregroundStyle(SilkTheme.ink)
        .background(SilkTheme.paper.ignoresSafeArea())
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if mode == .ebook {
                    Button {
                        ebookShare = currentEbookArtifact
                    } label: {
                        Label(useAI ? "分享 AI 还原 PDF" : "分享电子书 PDF", systemImage: "square.and.arrow.up")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityIdentifier("ebook.share")
                    .disabled(currentEbookArtifact == nil || exporting)
                } else {
                    Button {
                        UIPasteboard.general.string = mode == .text ? selectedText : document.fullText
                    } label: {
                        Label("复制文字", systemImage: "doc.on.doc")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(mode == .text ? selectedText.isEmpty : !hasText)
                }

                Menu {
                    let recognizing = environment.ocr.isWorking(on: document.id)
                    Button(hasText ? "扫描页 PDF（可搜索）" : "扫描页 PDF", systemImage: "doc.richtext") { export(.pdf) }
                        .disabled(recognizing)
                    if recognizing { Text("文字识别完成后可导出 PDF") }
                    Button(useAIText && mode == .text ? "AI 校对文字（TXT）" : "文字文件（TXT）", systemImage: "text.document") {
                        export(.text)
                    }
                    .disabled(mode == .text ? selectedText.isEmpty : !hasText)
                    Button(mode == .ebook && useAI ? "导出 AI 还原 PDF" : "导出原版复刻 PDF（离线矢量版）",
                           systemImage: "book.closed") {
                        if mode == .ebook && useAI {
                            ebookShare = currentEbookArtifact
                        } else if let cached = ebook.result(for: ebookKey, style: ebookStyle) {
                            ebookShare = cached
                        } else {
                            export(.replicaPDF)
                        }
                    }
                    .disabled(mode == .ebook && useAI ? currentEbookArtifact == nil : ebook.task != nil)
                    Button("分享图片", systemImage: "photo.on.rectangle") { export(.images) }
                    Button("存入相册", systemImage: "square.and.arrow.down") { export(.images, toPhotos: true) }
                } label: {
                    Label("导出", systemImage: mode == .ebook ? "ellipsis" : "square.and.arrow.up")
                        .labelStyle(.iconOnly)
                }
                .disabled(exporting || document.pages.isEmpty)
            }
        }
        .overlay {
            if let reflowProgress {
                reflowProgressCard(reflowProgress)
            } else if exporting {
                ProgressView("正在导出…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .onChange(of: mode) { _, selection in
            if selection == .ebook {
                if useAI, restoration.renderedStyle != ebookStyle { renderAI() }
                if !useAI { generateEbook() }
            } else {
                ebook.stop()
                holdingSource = false
                accessibleSource = false
            }
        }
        .onChange(of: useAI) { _, value in
            holdingSource = false
            accessibleSource = false
            if value, restoration.hasPages, restoration.renderedStyle != ebookStyle, !restoration.rendering { renderAI() }
            if !value, mode == .ebook { generateEbook() }
        }
        .onChange(of: restoration.completedRuns) {
            // A finished run lands on its result: no banner to tap.
            withAnimation(.snappy) {
                useAI = true
                useAIText = true
            }
        }
        .onChange(of: restoration.renderedStyle) { _, style in
            if useAI, let style, style != ebookStyle { renderAI() }
        }
        .onChange(of: key) { _, key in
            ebook.updateKey(key, style: ebookStyle)
            restoration.reset()
            sourceIndex = 0
            useAI = false
            useAIText = false
            if mode == .ebook { generateEbook() }
        }
        .onChange(of: ebookStyle) {
            if mode == .ebook {
                if !useAI { generateEbook() }
                if restoration.hasPages { renderAI() }
            }
        }
        .onChange(of: environment.aiProviders.cacheRevision) {
            restoration.reset()
            useAI = false
            useAIText = false
        }
        .task(id: mode == .pages ? nil : key) {
            guard mode != .pages, !restoration.working else { return }
            await restoration.open(key, sources: aiSources, cache: environment.aiProviders.cache, style: ebookStyle)
            if restoration.hasPages {
                useAI = true
                useAIText = true
            }
        }
        .task {
            if startsAIRestore {
                mode = .ebook
                chooseAI(Set(document.pages.indices))
            }
        }
        .onAppear {
            if mode == .ebook {
                if useAI, restoration.renderedStyle != ebookStyle { renderAI() }
                if !useAI, !ebook.cancelled, !ebook.failed { generateEbook() }
            }
        }
        .onDisappear {
            reflowTask?.cancel()
            ebook.stop()
            restoration.stop()
        }
        .sheet(isPresented: $showAISettings) {
            NavigationStack {
                AIProviderSettings()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showAISettings = false }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
            }
        }
        .alert("还没有可用模型", isPresented: Binding(get: { missingVision != nil },
                                                 set: { if !$0 { missingVision = nil } }),
               presenting: missingVision) { provider in
            Button("编辑供应商") { providerToEdit = provider }
            Button("取消", role: .cancel) {}
        } message: { provider in
            Text("\(provider.name) 还没有模型。拉取模型列表或添加模型 ID 后即可生成。")
        }
        .alert("模型不支持识图", isPresented: Binding(get: { restoration.rejectedModel != nil },
                                               set: { if !$0 { restoration.rejectedModel = nil } }),
               presenting: restoration.rejectedModel) { rejected in
            ForEach(alternatives(to: rejected).prefix(3), id: \.id) { model in
                Button("改用 \(model.id) 重试") { retry(rejected, with: model) }
            }
            Button("选择其他模型") {
                failureRetrySelection = nil
                plannedPages = AIPageSelection(indices: retryIndices(rejected), rerun: true)
            }
            Button("取消", role: .cancel) {}
        } message: { rejected in
            Text("\(rejected.model.id) 回报不接受图片，已从识图模型中移除。可改用 \(rejected.provider.name) 的其他模型重试失败页。")
        }
        .sheet(item: $providerToEdit) { provider in
            NavigationStack {
                AIProviderEditor(provider: provider, isNew: false)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { providerToEdit = nil }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
            }
        }
        .sheet(item: $plannedPages) { pageSelection in
            aiRequestView(pageSelection)
        }
        .sheet(isPresented: $showAIFailures, onDismiss: { failureRetrySelection = nil }) {
            failureSheet
        }
        .sheet(isPresented: $showProofreading) {
            let pages = aiSources
            AIProofreadView(sources: pages, pages: restoration.pages, index: sourceIndex) { edited in
                try await restoration.save(edited, pageIDs: pages.map(\.id), identity: key, sources: pages,
                                           style: ebookStyle, cache: environment.aiProviders.cache)
            }
        }
        .sheet(item: $ebookShare) { artifact in
            ReflowShareSheet(urls: [artifact.url]) { ebookShare = nil }
        }
        .sheet(item: $shareFiles, onDismiss: {
            if let shareFolder { try? FileManager.default.removeItem(at: shareFolder) }
            shareFolder = nil
        }) { files in
            if directlyShareExport {
                ReflowShareSheet(urls: files.urls) { shareFiles = nil }
            } else {
                NavigationStack {
                    List {
                        ForEach(files.urls, id: \.self) { url in
                            Label(url.lastPathComponent, systemImage: "doc")
                        }
                        ShareLink(items: files.urls) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                    }
                    .navigationTitle("导出文件")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { shareFiles = nil }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                }
            }
        }
        .alert(exportMessage ?? "", isPresented: Binding(
            get: { exportMessage != nil },
            set: { if !$0 { exportMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        }
    }

    private var aiSources: [ScanExportPage] {
        ScanExport.pages(for: document, in: environment.library)
    }

    private var currentEbookArtifact: EbookArtifact? {
        if useAI {
            guard !restoration.working, restoration.renderedStyle == ebookStyle else { return nil }
            return restoration.artifact
        }
        return ebook.result(for: ebookKey, style: ebookStyle)
    }

    private var availableAIProviders: [VisionProvider] { environment.aiProviders.selectableProviders }

    private var currentAIModel: AIRequestView.ModelChoice? {
        guard let id = restoration.providerID, let model = restoration.modelID,
              availableAIProviders.contains(where: { provider in
                  provider.id == id && provider.models.contains { $0.id == model && $0.visible && $0.supportsVision }
              }) else { return nil }
        return .init(providerID: id, modelID: model)
    }

    // MARK: Single control row

    private var ebookControlBar: some View {
        ReadingControlBar {
            if let progress = restoration.progress {
                AIProgressChip(completed: progress.completed, total: progress.total, startedAt: restoration.startedAt,
                               slowed: restoration.stage == "已降为单页处理") { restoration.cancelGeneration() }
            } else {
                if restoration.hasPages {
                    Menu {
                        Picker("电子书版本", selection: $detail.useAI) {
                            Label("AI 还原", systemImage: "sparkles").tag(true)
                            Label("本地复刻", systemImage: "text.book.closed").tag(false)
                        }
                        Divider()
                        Button("选页重跑…", systemImage: "arrow.clockwise") {
                            chooseAI(Set(document.pages.indices), rerun: true)
                        }
                    } label: {
                        ControlChip(title: useAI ? "AI 还原" : "本地复刻", symbol: useAI ? "sparkles" : "text.book.closed",
                                    emphasized: useAI)
                    }
                    .accessibilityLabel("电子书版本：\(useAI ? "AI 还原" : "本地复刻")")
                    .accessibilityIdentifier("ai.ebook.version")
                } else {
                    ControlChip(title: "本地复刻", symbol: "text.book.closed", chevron: false)
                        .accessibilityIdentifier("ai.ebook.localLabel")
                }
                PaperMenu(style: $ebookStyle)
                    .disabled(restoration.rendering && useAI)
                Spacer(minLength: 4)
                if !restoration.failures.isEmpty {
                    FailureBadge(count: restoration.failures.count) { showAIFailures = true }
                }
                if !restoration.hasPages {
                    AIActionChip(title: "AI 还原") { chooseAI(Set(document.pages.indices)) }
                        .accessibilityIdentifier("ai.ebook.restore")
                }
            }
        }
        .disabled(exporting)
        .animation(.snappy, value: restoration.progress == nil)
    }

    private var textControlBar: some View {
        ReadingControlBar {
            if let progress = restoration.progress {
                AIProgressChip(completed: progress.completed, total: progress.total, startedAt: restoration.startedAt,
                               slowed: restoration.stage == "已降为单页处理") { restoration.cancelGeneration() }
            } else {
                if restoration.hasPages {
                    Menu {
                        Picker("文字版本", selection: $detail.useAIText) {
                            Label("AI 校对", systemImage: "sparkles").tag(true)
                            Label("本地 OCR", systemImage: "text.viewfinder").tag(false)
                        }
                    } label: {
                        ControlChip(title: useAIText ? "AI 校对" : "本地 OCR",
                                    symbol: useAIText ? "sparkles" : "text.viewfinder", emphasized: useAIText)
                    }
                    .accessibilityLabel("文字版本：\(useAIText ? "AI 校对" : "本地 OCR")")
                    .accessibilityIdentifier("ai.text.version")
                } else {
                    ControlChip(title: "本地 OCR", symbol: "text.viewfinder", chevron: false)
                }
                Spacer(minLength: 4)
                if !restoration.failures.isEmpty {
                    FailureBadge(count: restoration.failures.count) { showAIFailures = true }
                }
                if !restoration.hasPages {
                    AIActionChip(title: "AI 校对") { chooseAI(Set(document.pages.indices)) }
                        .disabled(restoration.working || document.pages.isEmpty)
                        .accessibilityIdentifier("ai.text.restore")
                }
            }
        }
    }

    // MARK: Book

    private var currentSource: URL? {
        let sources = aiSources
        return detail.sourceURL(in: sources)
    }

    @ViewBuilder
    private func ebookContent(_ key: EbookKey) -> some View {
        let source = currentSource
        let compare = (holdingSource || accessibleSource) && loadedSource == source
        Group {
            if useAI {
                if let artifact = restoration.artifact {
                    EbookPDFView(artifact: artifact, onSourcePage: { sourceIndex = $0 },
                                 comparisonImage: compare ? sourceImage : nil)
                        .accessibilityLabel(compare ? "第 \(sourceIndex + 1) 页原图" : "AI 还原 PDF")
                        .accessibilityIdentifier("ai.ebook.pdf")
                        .overlay(alignment: .bottom) {
                            if restoration.rendering {
                                Label("正在本机排版…", systemImage: "wand.and.sparkles")
                                    .font(.footnote)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .glassBar(cornerRadius: 16)
                                    .padding(.bottom, 8)
                            }
                        }
                } else if restoration.working || restoration.rendering {
                    ProgressView(restoration.rendering ? "正在本机排版 PDF…" : "正在还原扫描页…")
                        .frame(maxHeight: .infinity)
                } else {
                    ContentUnavailableView("暂无 AI 还原预览", systemImage: "book.closed")
                }
            } else {
                EbookPreviewView(preview: ebook, key: key, style: $ebookStyle, disablesTypography: exporting,
                                 showsTypography: false, onSourcePage: { sourceIndex = $0 },
                                 comparisonImage: compare ? sourceImage : nil, retry: generateEbook)
            }
        }
        #if DEBUG
        .onChange(of: compare) { _, visible in
            if visible { AIRestoreAcceptance.captureHold() }
        }
        #endif
        .task(id: source) {
            sourceImage = nil
            loadedSource = nil
            guard let source else { return }
            let image = await Task.detached {
                let thumbnail = try? ImageFile.loadThumbnail(source, maxPixelSize: 2048)
                return thumbnail.map { UIImage(cgImage: $0) }
            }.value
            if !Task.isCancelled {
                sourceImage = image
                loadedSource = source
            }
        }
    }

    private var ebookFooter: some View {
        let source = currentSource
        let hasArtifact = useAI ? restoration.artifact != nil : ebook.displayResult(for: ebookKey) != nil
        return HStack(spacing: 22) {
            if useAI, let renderError = restoration.renderError {
                Button(renderError, systemImage: "arrow.clockwise", action: renderAI)
                    .font(.footnote)
                    .lineLimit(1)
            } else {
                Text(accessibleSource ? "返回电子书" : "按住看原图")
                    .foregroundStyle(SilkTheme.accent)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .onLongPressGesture(minimumDuration: 0, maximumDistance: 32, pressing: {
                        holdingSource = $0
                    }, perform: {})
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { accessibleSource.toggle() }
                    .accessibilityIdentifier("ai.ebook.holdOriginal")
                    .disabled(sourceImage == nil || loadedSource != source || !hasArtifact)
                if useAI {
                    Button("校对原图", systemImage: "rectangle.split.1x2") { showProofreading = true }
                        .accessibilityIdentifier("ai.ebook.proofread")
                        .disabled(restoration.working || restoration.rendering || source == nil || restoration.artifact == nil)
                }
            }
        }
        .font(.subheadline.weight(.medium))
        .frame(height: 34)
        .padding(.bottom, 2)
        .opacity(hasArtifact || restoration.renderError != nil ? 1 : 0)
    }

    private var failureSheet: some View {
        Group {
            if let failureRetrySelection {
                aiRequestView(failureRetrySelection)
            } else {
                NavigationStack {
                    List {
                        Section {
                            ForEach(restoration.failures.keys.sorted(), id: \.self) { index in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("第 \(index + 1) 页").font(.subheadline.weight(.semibold))
                                    Text(restoration.failures[index, default: ""])
                                        .font(.footnote)
                                        .foregroundStyle(SilkTheme.secondary)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        } footer: {
                            Text("未还原的页面暂用本地复刻排版。")
                        }
                        Button("重试失败页", systemImage: "arrow.clockwise") {
                            failureRetrySelection = AIPageSelection(indices: Set(restoration.failures.keys), rerun: true)
                        }
                        .disabled(restoration.working || availableAIProviders.isEmpty)
                    }
                    .navigationTitle("\(restoration.failures.count) 页还原失败")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showAIFailures = false }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    // MARK: Text

    private var selectedText: String {
        guard useAIText else { return document.fullText }
        return document.orderedPages.indices.compactMap { index in
            correctedText(at: index) ?? document.orderedPages[index].recognizedText
        }.joined(separator: "\n\n")
    }

    private func correctedText(at index: Int) -> String? {
        restoration.plainText(at: index)
    }

    // MARK: Actions

    private func aiRequestView(_ pageSelection: AIPageSelection) -> some View {
        AIRequestView(providers: availableAIProviders, pageCount: document.pages.count,
                      initialPages: pageSelection.indices, current: currentAIModel,
                      rerun: pageSelection.rerun) { selection in
            showAIFailures = false
            restoration.start(selection, rerun: pageSelection.rerun, identity: ebookKey, sources: aiSources,
                              store: environment.aiProviders, style: ebookStyle) { exportMessage = $0 }
        }
    }

    private func alternatives(to rejected: AIRestoration.Request) -> [VisionModel] {
        availableAIProviders.first { $0.id == rejected.provider.id }?.models.filter {
            $0.visible && $0.supportsVision && $0.id != rejected.model.id
        } ?? []
    }

    /// The refusing model produced nothing usable, so the next model gets the whole original selection.
    private func retryIndices(_ rejected: AIRestoration.Request) -> Set<Int> { rejected.indices }

    private func retry(_ rejected: AIRestoration.Request, with model: VisionModel) {
        guard let provider = availableAIProviders.first(where: { $0.id == rejected.provider.id }) else { return }
        let indices = retryIndices(rejected)
        restoration.rejectedModel = nil
        restoration.start(.init(provider: provider, model: model, indices: indices), rerun: true, identity: ebookKey,
                          sources: aiSources, store: environment.aiProviders, style: ebookStyle) { exportMessage = $0 }
    }

    private func chooseAI(_ indices: Set<Int>, rerun: Bool = false) {
        environment.aiProviders.refreshCredentials()
        guard !availableAIProviders.isEmpty else {
            let store = environment.aiProviders
            if let provider = store.providers.first(where: { store.keyLabels[$0.id] != nil }) {
                missingVision = provider
            } else {
                showAISettings = true
            }
            return
        }
        plannedPages = AIPageSelection(indices: indices, rerun: rerun)
    }

    private func renderAI() {
        restoration.render(ebookKey, sources: aiSources, style: ebookStyle)
    }

    private var ebookKey: EbookKey {
        EbookKey(document: document, library: environment.library)
    }

    private func generateEbook() {
        let pages = ScanExport.pages(for: document, in: environment.library)
        guard !pages.isEmpty else { return }
        let key = ebookKey
        ebook.start(for: key, style: ebookStyle, title: key.title,
                    initialProgress: .reflow(.reading(completed: 0, total: pages.count))) { report in
            let book = try await ReflowPipeline().prepareReplica(sources: pages.map(\.imageURL),
                                                          savedRecognition: { pages[$0].recognizedText }) {
                await report(.reflow($0))
            }
            return EbookSource(book: book)
        }
    }

    private func export(_ format: ScanExportFormat, toPhotos: Bool = false) {
        guard !exporting else { return }
        exporting = true
        let title = document.title
        let pages = ScanExport.pages(for: document, in: environment.library)
        let textOverride = format == .text && mode == .text && useAIText
            ? pages.indices.map { correctedText(at: $0) ?? pages[$0].text } : nil
        let style = ebookStyle
        let isReflow = format == .replicaPDF
        if isReflow { reflowProgress = .reading(completed: 0, total: pages.count) }
        let task = Task {
            defer {
                exporting = false
                reflowProgress = nil
                reflowTask = nil
                cancellingReflow = false
            }
            do {
                let files = try await ScanExport.makeFiles(title: title, pages: pages, format: format,
                                                             exporter: environment.exporter, style: style, textOverride: textOverride) { progress in
                    await MainActor.run { reflowProgress = progress }
                }
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: files.folder)
                    return
                }
                if toPhotos {
                    defer { try? FileManager.default.removeItem(at: files.folder) }
                    try await ScanExport.saveToPhotos(files.urls, using: environment.photos)
                    exportMessage = "已存入相册"
                } else {
                    directlyShareExport = isReflow
                    shareFolder = files.folder
                    shareFiles = files
                }
            } catch is CancellationError {
                return
            } catch ScanExportError.photosPermission {
                exportMessage = "请在系统设置中允许添加照片，再试一次。"
            } catch {
                if !Task.isCancelled {
                    exportMessage = isReflow
                        ? "无法生成重排 PDF，请重试。原版扫描底稿已保留。"
                        : "无法导出，请检查剩余空间后重试。"
                }
            }
        }
        if isReflow { reflowTask = task }
    }

    private func reflowProgressCard(_ progress: ReflowProgress) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(cancellingReflow ? "正在取消…" : "正在复刻原书版面").font(.headline)
            switch progress {
            case let .reading(completed, total):
                ProgressView(value: Double(completed), total: Double(total)) {
                    Text("已处理 \(completed) / \(total) 页")
                }
            case .writingPDF:
                ProgressView("正在生成 PDF…")
            }
            Text("离线文字重排可能含识别偏差。原版扫描底稿会完整保留。")
                .font(.footnote)
                .foregroundStyle(SilkTheme.secondary)
            Button("取消导出") {
                cancellingReflow = true
                reflowTask?.cancel()
            }
            .buttonStyle(SilkAction())
            .disabled(cancellingReflow)
        }
        .padding(20)
        .paperCard()
        .frame(maxWidth: 360)
        .padding()
    }

    private var textContent: some View {
        let working = environment.ocr.isWorking(on: document.id)
        let awaitingOCR = document.pages.contains { $0.recognizedText == nil }
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if working && !useAIText {
                    ProgressView("正在识别文字…")
                } else if awaitingOCR && !useAIText {
                    Button("继续识别文字", systemImage: "text.viewfinder") { environment.ocr.retry(document.id) }
                }
                if !selectedText.isEmpty {
                    Text(SearchHighlight.text(selectedText, query: query))
                        .font(.body)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if !working, !awaitingOCR {
                    Text("没有识别出文字").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .paperCard()
            .padding()
        }
    }

}

/// 从磁盘异步加载页面图片。
struct PageImageView: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .padding()
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            image = await Task.detached { UIImage(contentsOfFile: url.path(percentEncoded: false)) }.value
        }
    }
}


/// Keep a visible dismissal control around the system share action.
struct ReflowShareSheet: View {
    let urls: [URL]
    let onCompletion: @MainActor @Sendable () -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(urls, id: \.self) { url in
                    Label(url.lastPathComponent, systemImage: "doc")
                }
                ShareLink(items: urls) {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            }
            .navigationTitle("分享文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onCompletion)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }
}
