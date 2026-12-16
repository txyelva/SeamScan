import AppKit
import LibraryKit
import ScanKit
import ScanSewAppCore
import SwiftUI
import UniformTypeIdentifiers

struct DocumentWorkbenchView: View {
    let document: ScanDocument
    let library: LibraryStore
    let back: () -> Void
    @Environment(MacEnvironment.self) private var environment
    @State private var detail = DocumentDetailModel()
    @State private var paper = Paper.book
    @State private var split = false
    @State private var showOptions = false
    @State private var showFailures = false
    @State private var notice: String?
    @State private var base: ReflowBook?
    @State private var baseKey: EbookKey?
    @State private var pendingPaper = false
    @State private var corrections: [AIRestoredPage?] = []
    @State private var scanned: EbookArtifact?
    @State private var editRevision = UUID()
    @State private var replica = EbookPreviewModel<ReplicaRequest>()

    private enum Paper: String, CaseIterable {
        case book = "书纸", white = "纯白", night = "夜间"
    }

    private var key: EbookKey { EbookKey(document: document, library: library) }
    private var pages: [ScanExportPage] { ScanExport.pages(for: document, in: library) }
    private var restoration: AIRestoration { detail.restoration }
    private var store: AIProviderStore { environment.aiProviders }
    private var style: ReflowStyle { ReflowStyle(paper: paper == .book ? .warm : .white) }
    private var artifact: EbookArtifact? {
        detail.mode == .pages ? scanned : detail.useAI ? restoration.artifact : replica.displayResult(for: ReplicaRequest(key: key, style: style, editRevision: editRevision))
    }

    private var source: URL? {
        let originals = document.orderedPages
        guard originals.indices.contains(detail.sourceIndex) else { return nil }
        return library.url(forRelativePath: originals[detail.sourceIndex].originalImagePath)
    }

    private var textPages: [String?] {
        let snapshot = pages
        return snapshot.indices.map { index in
            if detail.useAI, let text = restoration.plainText(at: index) { return text }
            if corrections.indices.contains(index), let text = corrections[index]?.plainText { return text }
            return snapshot[index].text
        }
    }

    private var pdfPage: Binding<Int> {
        let ranges = artifact?.pageRanges ?? []
        return Binding {
            ProofreadPagination.pdfPage(for: detail.sourceIndex, ranges: ranges)
        } set: { index in
            if let next = ProofreadPagination.sourcePage(for: index, ranges: ranges, count: pages.count) {
                if next != detail.sourceIndex { detail.sourceIndex = next }
            }
        }
    }

    private var correctionURL: URL { library.directory(for: document).appending(path: "mac-replica-edits.json") }

    var body: some View {
        @Bindable var model = detail
        VStack(spacing: 0) {
            HStack {
                Button("文库", systemImage: "chevron.left", action: back)
                Text(document.title).font(.headline).lineLimit(1)
                Spacer()
                Picker("阅读方式", selection: $model.mode) {
                    Text("扫描页").tag(DocumentReadingMode.pages)
                    Text("电子书").tag(DocumentReadingMode.ebook)
                    Text("文字").tag(DocumentReadingMode.text)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }.padding(12)
            HStack(spacing: 10) {
                if detail.mode != .pages {
                    if restoration.hasPages {
                        Picker("版本", selection: $model.useAI) {
                            Text("原版复刻").tag(false)
                            Text("AI 还原版").tag(true)
                        }.labelsHidden().fixedSize()
                    }
                    if let progress = restoration.progress {
                        ProgressView(value: Double(progress.completed), total: Double(progress.total))
                            .frame(width: 58)
                        Text("\(progress.completed)/\(progress.total)").monospacedDigit()
                            .help(restoration.stage)
                        Button("取消") { restoration.cancelGeneration() }
                    } else {
                        Button("AI 还原", systemImage: "sparkles") { showOptions = true }
                            .disabled(pages.isEmpty || restoration.working)
                    }
                    if !restoration.failures.isEmpty { failureButton }
                }
                Spacer(minLength: 5)
                if detail.mode == .ebook {
                    Picker("纸张", selection: $paper) {
                        ForEach(Paper.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                    Toggle("并排校对", systemImage: "rectangle.split.2x1", isOn: $split)
                        .toggleStyle(.button)
                }
                if detail.mode == .text {
                    let text = textPages
                    let hasText = text.contains { $0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
                    Button("复制") {
                        NSPasteboard.general.clearContents()
                        if !NSPasteboard.general.setString(text.compactMap { $0 }.joined(separator: "\n\n"), forType: .string) {
                            notice = "未能拷贝文字，请重试。"
                        }
                    }
                    .disabled(!hasText)
                    Button("导出 TXT") { exportText(text) }.disabled(!hasText)
                } else {
                    Button("导出 PDF") { if let artifact { savePDF(artifact) } }.disabled(artifact == nil)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.regularMaterial)
            Divider()
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { detail.mode = .ebook }
        .task(id: key) {
            scanned = nil
            detail.sourceIndex = 0
            let identity = key
            await restoration.open(identity, sources: pages, cache: store.cache, style: style)
            guard !Task.isCancelled else { return }
            if restoration.hasPages, restoration.renderedStyle != style {
                restoration.render(identity, sources: pages, style: style)
            }
        }
        .task(id: ReplicaRequest(key: key, style: style, editRevision: editRevision)) { renderReplica() }
        .task(id: detail.mode) {
            guard detail.mode == .pages, scanned == nil, !pages.isEmpty else { return }
            do {
                let files = try await ScanExport.makeFiles(title: document.title, pages: pages,
                    format: .pdf, exporter: PDFKitExporter(), exportsDirectory: .temporaryDirectory)
                scanned = EbookArtifact(files: files)
            } catch is CancellationError {} catch { notice = error.localizedDescription }
        }
        .onChange(of: paper) {
            if restoration.working { pendingPaper = true }
            else if restoration.hasPages, restoration.renderedStyle != style {
                restoration.render(key, sources: pages, style: style)
            }
        }
        .onChange(of: restoration.working) { _, working in
            guard !working else { return }
            if !restoration.hasPages { detail.useAI = false }
            if pendingPaper {
                pendingPaper = false
                if restoration.hasPages { restoration.render(key, sources: pages, style: style) }
            }
        }
        .onChange(of: restoration.completedRuns) { detail.useAI = true; detail.mode = .ebook }
        .onDisappear { restoration.reset(); replica.stop() }
        .sheet(isPresented: $showOptions) {
            AIPagePicker(count: pages.count, providers: store.selectableProviders) { request in
                start(request)
            }
        }
        .alert("文档", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好") { notice = nil }
        } message: { Text(notice ?? "") }
    }

    private nonisolated struct ReplicaRequest: Equatable, Sendable {
        let key: EbookKey
        let style: ReflowStyle
        let editRevision: UUID
    }

    @ViewBuilder private var content: some View {
        if detail.mode == .text {
            let text = textPages.compactMap { $0 }.joined(separator: "\n\n")
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if environment.ocr?.isWorking(on: document.id) == true || restoration.working {
                    ProgressView("正在识别文字…")
                } else {
                    ContentUnavailableView("暂无识别文字", systemImage: "text.magnifyingglass",
                                           description: Text("请检查扫描页是否清晰，或切换到页面查看原件。"))
                }
            } else {
                ScrollView {
                    Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(24)
                }
            }
        } else if let artifact {
            if detail.mode == .ebook && split {
                ProofreadSplitView(source: source, pdf: artifact.url, sourceIndex: $detail.sourceIndex,
                                   pdfPage: pdfPage, pageCount: pages.count, night: paper == .night,
                                   drafts: detail.useAI ? restoration.pages : corrections,
                                   canEdit: !restoration.working, save: saveCorrections)
            } else {
                MacPDFView(url: artifact.url, page: pdfPage, night: detail.mode == .ebook && paper == .night)
            }
        } else if let error = detail.useAI ? restoration.renderError : nil {
            ContentUnavailableView {
                Label(error, systemImage: "exclamationmark.triangle")
            } actions: {
                Button("重新排版") { restoration.render(key, sources: pages, style: style) }
            }
        } else if pages.isEmpty {
            ContentUnavailableView("文档没有扫描页", systemImage: "doc")
        } else if replica.failed && !detail.useAI && detail.mode == .ebook {
            ContentUnavailableView {
                Label("无法生成复刻 PDF", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("重试", action: renderReplica)
            }
        } else {
            ProgressView("正在本机排版 PDF…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var failureButton: some View {
        Button("⚠ \(restoration.failures.count)") { showFailures.toggle() }
            .foregroundStyle(.orange)
            .popover(isPresented: $showFailures) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(restoration.failures.keys.sorted(), id: \.self) { index in
                            HStack {
                                Text("第 \(index + 1) 页 · \(restoration.failures[index] ?? "")")
                                Spacer()
                                Button("重试") { retry(index) }.disabled(restoration.working)
                            }
                        }
                    }.padding()
                }.frame(width: 340, height: 170)
            }
    }

    private func start(_ request: AIRestoration.Request, rerun: Bool = false) {
        restoration.start(request, rerun: rerun, identity: key, sources: pages, store: store, style: style) {
            notice = $0
        }
    }

    private func retry(_ index: Int) {
        guard let provider = store.selectableProviders.first(where: { $0.id == restoration.providerID }),
              let model = provider.models.first(where: { $0.id == restoration.modelID && $0.supportsVision }) else {
            showFailures = false
            showOptions = true
            return
        }
        start(.init(provider: provider, model: model, indices: [index]), rerun: true)
    }

    private func renderReplica() {
        let pages = pages
        guard !pages.isEmpty else { return }
        let identity = key
        let style = style
        let revision = editRevision
        let cacheURL = correctionURL
        replica.start(for: ReplicaRequest(key: identity, style: style, editRevision: revision), style: style, initialProgress: .reflow(.reading(completed: 0, total: pages.count))) { report in
            let book: ReflowBook
            if let base, baseKey == identity { book = base }
            else {
                book = try await ReflowPipeline().prepareReplica(sources: pages.map(\.imageURL),
                                                                 savedRecognition: { pages[$0].recognizedText }) {
                    await report(.reflow($0))
                }
                try Task.checkCancellation()
                base = book
                baseKey = identity
                let saved = (try? Data(contentsOf: cacheURL)).flatMap {
                    try? JSONDecoder().decode([UUID: AIRestoredPage].self, from: $0)
                } ?? [:]
                let original = (book.replicaPages ?? []).map { Optional(AIRestoredPage(replica: $0)) }
                corrections = zip(pages, original).map { page, fallback in
                    guard let edit = saved[page.id], let fallback, AIRestoration.isProofread(edit, of: fallback)
                    else { return fallback }
                    return edit
                }
            }
            let drafts = corrections
            guard revision == editRevision else { throw CancellationError() }
            await report(.reflow(.writingPDF))
            return try await ScanExport.renderEbook(title: identity.title,
                source: EbookSource(book: book.applyingReplicaCorrections(drafts)), style: style,
                exportsDirectory: .temporaryDirectory)
        }
    }

    private func saveCorrections(_ edited: [AIRestoredPage?]) async throws {
        if detail.useAI {
            try await restoration.save(edited, pageIDs: pages.map(\.id), identity: key,
                                       sources: pages, style: style, cache: store.cache)
        } else {
            guard let base, baseKey == key else { throw ScanError.exportFailed }
            let updatedBook = try base.applyingReplicaCorrections(edited)
            let identity = key
            let style = style
            let editedFile = try await ScanExport.renderEbook(title: identity.title, source: EbookSource(book: updatedBook),
                                                              style: style, exportsDirectory: .temporaryDirectory)
            let saved = zip(pages, edited).reduce(into: [UUID: AIRestoredPage]()) { values, entry in
                values[entry.0.id] = entry.1
            }
            try JSONEncoder().encode(saved).write(to: correctionURL, options: .atomic)
            corrections = edited
            editRevision = UUID()
            replica.start(for: ReplicaRequest(key: identity, style: style, editRevision: editRevision),
                          style: style, initialProgress: .reflow(.writingPDF)) { _ in editedFile }
        }
    }

    private func savePDF(_ artifact: EbookArtifact) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = artifact.url.lastPathComponent
        Task {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            do { try await MacLibraryExport.savePDF(artifact.url, to: url) }
            catch { notice = error.localizedDescription }
        }
    }

    private func exportText(_ text: [String?]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(ScanExport.safeName(document.title)).txt"
        Task {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            do { try await MacLibraryExport.saveText(text, to: url) }
            catch { notice = error.localizedDescription }
        }
    }
}

private struct AIPagePicker: View {
    let count: Int
    let providers: [VisionProvider]
    let start: (AIRestoration.Request) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var providerID: UUID?
    @State private var modelID = ""
    @State private var selected: Set<Int> = []

    private var provider: VisionProvider? { providers.first { $0.id == providerID } }
    private var models: [VisionModel] { provider?.models.filter { $0.visible && $0.supportsVision } ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AI 还原").font(.title2.bold())
            if providers.isEmpty {
                Text("请在「偏好设置 → AI」中配置供应商、密钥和可识图的模型。")
                    .foregroundStyle(.secondary)
            } else {
                Picker("供应商", selection: $providerID) {
                    ForEach(providers) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("模型", selection: $modelID) { ForEach(models) { Text($0.id).tag($0.id) } }
                HStack {
                    Text("所选扫描页会发送给此供应商。").foregroundStyle(.secondary)
                    Spacer()
                    Button("全选") { selected = Set(0..<count) }
                    Button("清除") { selected.removeAll() }
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 80))]) {
                        ForEach(0..<count, id: \.self) { index in
                            Toggle("第 \(index + 1) 页", isOn: Binding(
                                get: { selected.contains(index) },
                                set: { if $0 { selected.insert(index) } else { selected.remove(index) } }
                            ))
                        }
                    }
                }.frame(height: 130)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                Button("还原 \(selected.count) 页") {
                    guard let provider, let model = models.first(where: { $0.id == modelID }) else { return }
                    start(.init(provider: provider, model: model, indices: selected))
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(selected.isEmpty || modelID.isEmpty)
            }
        }.padding(20).frame(width: 440)
        .onAppear { providerID = providers.first?.id; selected = Set(0..<count) }
        .onChange(of: providerID, initial: true) { modelID = models.first?.id ?? "" }
    }
}
