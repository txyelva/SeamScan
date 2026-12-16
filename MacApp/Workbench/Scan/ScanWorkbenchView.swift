import AppKit
import LibraryKit
import ScanKit
import ScanSewAppCore
import StitchKit
import SwiftUI

struct ScanWorkbenchView: View {
    @Bindable var model: ScanReviewModel
    @Binding var savedDocument: ScanDocument?
    @Environment(MacEnvironment.self) private var environment
    @State private var mode = ScanCompareView.Mode.both
    @State private var editsCrop = false
    @State private var choosing = false
    @State private var importing = false
    @State private var exporting = false
    @State private var error: String?
    @State private var splitPosition = 0.5

    private enum Look: String, CaseIterable {
        case enhanced = "自动增强", color = "彩色原貌", grayscale = "灰度", blackWhite = "黑白文档", original = "原图"

        var filter: ScanFilter {
            switch self {
            case .enhanced, .color: .enhanced
            case .grayscale: .grayscale
            case .blackWhite: .blackWhite
            case .original: .original
            }
        }

        init(_ processing: ScanReviewModel.DraftPage.Processing) {
            if processing.keepsOriginalColors { self = .color }
            else { self = Self.allCases.first { $0.filter == processing.filter } ?? .enhanced }
        }
    }

    var body: some View {
        Group {
            if model.pages.indices.contains(model.currentIndex) {
                editor(model.pages[model.currentIndex])
            } else {
                ScanImportView { choosing = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SilkTheme.paper)
        .overlay(alignment: .bottom) {
            if importing {
                ProgressView("正在导入…").padding(12).background(.regularMaterial, in: .capsule).padding()
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: ScanImportView.types, allowsMultipleSelection: true) {
            switch $0 {
            case .success(let urls): _ = importURLs(urls)
            case .failure(let issue): error = issue.localizedDescription
            }
        }
        .onChange(of: model.currentIndex) {
            splitPosition = 0.5
            editsCrop = false
        }
        .onChange(of: model.ebookKey) { savedDocument = nil }
        .dropDestination(for: URL.self) { urls, _ in importURLs(urls) }
        .importsItemProviders([.image, .pdf]) { providers in
            guard !providers.isEmpty, !busy else { return false }
            importing = true
            Task {
                defer { importing = false }
                do {
                    let scratch = try StitchWorkspace()
                    var urls: [URL] = []
                    for (index, provider) in providers.enumerated() {
                        urls.append(try await ScanImportView.copy(provider, into: scratch, index: index))
                    }
                    try await append(urls)
                    withExtendedLifetime(scratch) {}
                } catch { self.error = LocalDocumentImport.message(for: error) }
            }
            return true
        }
        .alert("扫描工作台", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private var busy: Bool { importing || model.isSaving || model.isSplitting || exporting }

    private func editor(_ page: ScanReviewModel.DraftPage) -> some View {
        VStack(spacing: 12) {
            HStack {
                Button("添加页面", systemImage: "plus") { choosing = true }.disabled(busy)
                Spacer()
                Picker("对比", selection: $mode) {
                    ForEach(ScanCompareView.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                Spacer()
                Button("存入文库", systemImage: "tray.and.arrow.down") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || savedDocument != nil)
                Button("导出扫描件 PDF", systemImage: "square.and.arrow.up") { export(.pdf) }
                    .disabled(busy)
            }
            HStack(alignment: .top, spacing: 14) {
                ScanCompareView(page: page, model: model, mode: mode, editsCrop: editsCrop && page.canEditCrop)
                    .id(page.id)
                    .disabled(busy)
                inspector(page).frame(width: 172)
            }
            pageStrip
            if model.isSaving || exporting {
                ProgressView(model.isSaving ? "正在保存…" : "正在识别和导出…").controlSize(.small)
            } else if let document = savedDocument {
                if environment.ocr?.isWorking(on: document.id) == true {
                    Text("已存入文库，正在离线识别文字").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("已存入文库 · \(document.title)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
    }

    private func inspector(_ page: ScanReviewModel.DraftPage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("页面调整").font(.headline)
                Picker("滤镜", selection: Binding(get: { Look(page.processing) }, set: {
                    model.setFilter($0.filter, forPageAt: model.currentIndex, keepsOriginalColors: $0 == .color)
                })) {
                    ForEach(Look.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("去手指 · 净边", isOn: Binding(get: { page.processing.clearsEdges }, set: {
                    model.setEdgeCleanup($0, forPageAt: model.currentIndex)
                }))
                Toggle("自动摆正", isOn: Binding(get: { page.processing.straightens }, set: {
                    model.setStraighten($0, forPageAt: model.currentIndex)
                }))
                Toggle("去弯曲", isOn: $model.flattensBookPages)
                Divider()
                Toggle("调整四角", isOn: $editsCrop).disabled(!page.canEditCrop)
                if editsCrop && page.canEditCrop {
                    Text("拖动角点，或选中角点后用方向键微调。").font(.caption).foregroundStyle(.secondary)
                    Button("重置四角") { model.applyCrop(.init(quad: .full), toPageWithID: page.id) }
                }
                Divider()
                Text("书籍跨页").font(.subheadline.weight(.semibold))
                if model.canSplitCurrentPage {
                    Button("自动拆页") { Task { await model.splitCurrentPageAutomatically() } }
                    Slider(value: $splitPosition, in: 0.10...0.90) { Text("中缝") }
                    Button("按中缝拆页") { model.splitCurrentPageManually(page, at: splitPosition) }
                }
                if model.canJoinCurrentSpread {
                    Button("还原跨页") { model.joinCurrentSpread() }
                }
                Toggle("统一开本", isOn: Binding(get: { model.unifiesBookLayout }, set: { model.setUnifiedBookLayout($0) }))
                Divider()
                Button("导出思源宋体复刻 PDF") { export(.replicaPDF) }
                if let message = model.errorMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(10)
        }
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 10))
        .disabled(busy)
    }

    private var pageStrip: some View {
        HStack {
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(Array(model.pages.enumerated()), id: \.element.id) { index, page in
                        Button {
                            model.currentIndex = index
                        } label: {
                            ScanPageThumbnail(model: model, page: page, index: index)
                        }
                        .buttonStyle(.bordered)
                        .tint(index == model.currentIndex ? .accentColor : .secondary)
                        .accessibilityLabel("第 \(index + 1) 页")
                        .accessibilityAddTraits(index == model.currentIndex ? .isSelected : [])
                    }
                }
                .padding(3)
            }
            Text("\(model.currentIndex + 1) / \(model.pages.count)").monospacedDigit()
                .foregroundStyle(.secondary)
            Button("前移", systemImage: "arrow.left") { model.moveCurrentPage(by: -1) }
                .disabled(model.currentIndex == 0)
            Button("后移", systemImage: "arrow.right") { model.moveCurrentPage(by: 1) }
                .disabled(model.currentIndex == model.pages.count - 1)
            Button("删除本页", systemImage: "trash") { model.deletePage(at: model.currentIndex) }
        }
        .disabled(busy)
    }

    private func importURLs(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, !busy else { return false }
        importing = true
        Task {
            defer { importing = false }
            do { try await append(urls) }
            catch { self.error = LocalDocumentImport.message(for: error) }
        }
        return true
    }

    private func append(_ urls: [URL]) async throws {
        let batch = try await ScanImportJob.prepare(urls)
        guard model.pages.count + batch.pageCount <= 300 else { throw LocalDocumentImport.Issue.tooMany }
        let first = model.pages.count
        batch.append(to: model, filter: .enhanced)
        model.currentIndex = first
    }

    private func save() {
        Task { _ = await saveIfNeeded() }
    }

    private func saveIfNeeded() async -> ScanDocument? {
        if let savedDocument { return savedDocument }
        guard let library = environment.library, let ocr = environment.ocr else {
            error = "无法打开文库。请检查磁盘空间后重新打开工作台。"
            return nil
        }
        let succeeded = await model.save(to: library, enhancer: CoreImageEnhancer(), ocr: ocr) {
            savedDocument = $0
        }
        if !succeeded { error = model.errorMessage }
        return savedDocument
    }

    private func export(_ format: ScanExportFormat) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = format == .pdf ? "扫描文档.pdf" : "扫描文档-原版复刻.pdf"
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let destination = panel.url else { return }
            Task { await export(format, to: destination) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func export(_ format: ScanExportFormat, to destination: URL) async {
        guard !busy else { return }
        exporting = true
        defer { exporting = false }
        guard let document = await saveIfNeeded(), let library = environment.library else { return }
        while environment.ocr?.isWorking(on: document.id) == true {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
        }
        do {
            let files = try await ScanExport.makeFiles(title: document.title, pages: ScanExport.pages(for: document, in: library),
                                                       format: format, exporter: PDFKitExporter(), exportsDirectory: .temporaryDirectory)
            defer { try? FileManager.default.removeItem(at: files.folder) }
            try await MacLibraryExport.savePDF(files.urls[0], to: destination)
        } catch {
            self.error = "无法导出 PDF。请检查保存位置后重试。"
        }
    }
}

private struct ScanPageThumbnail: View {
    let model: ScanReviewModel
    let page: ScanReviewModel.DraftPage
    let index: Int
    @State private var thumbnail: CGImage?

    var body: some View {
        VStack(spacing: 3) {
            Group {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
                } else {
                    Image(systemName: "doc")
                }
            }
            .frame(width: 44, height: 48)
            Text("\(index + 1)").font(.caption.monospacedDigit())
        }
        .task(id: model.cropGeometry(for: page)) {
            let loaded = try? await model.thumbnailCGImage(for: page)
            if !Task.isCancelled { thumbnail = loaded }
        }
    }
}
