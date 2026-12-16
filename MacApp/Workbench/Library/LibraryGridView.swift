import AppKit
import LibraryKit
import ScanKit
import ScanSewAppCore
import SharedKit
import SwiftData
import SwiftUI

struct LibraryWorkspace: View {
    @Environment(MacEnvironment.self) private var environment

    var body: some View {
        if let library = environment.library {
            LibraryGridView(library: library).modelContainer(library.container)
        } else {
            ContentUnavailableView("无法打开文库", systemImage: "books.vertical")
        }
    }
}

struct LibraryGridView: View {
    let library: LibraryStore
    @Query(sort: \ScanDocument.createdAt, order: .reverse) private var documents: [ScanDocument]
    @AppStorage("mac.library.grid") private var grid = true
    @State private var query = ""
    @State private var sort = Sort.newest
    @State private var selection: Set<UUID> = []
    @State private var opened: UUID?
    @State private var rename: ScanDocument?
    @State private var title = ""
    @State private var confirmDelete = false
    @State private var exporting = false
    @State private var notice: String?

    private enum Sort: String, CaseIterable {
        case newest = "最新", oldest = "最早", title = "标题"
    }

    private var visible: [ScanDocument] {
        let matches = LibraryStore.matching(documents, query: query)
        switch sort {
        case .newest: return matches
        case .oldest: return Array(matches.reversed())
        case .title: return matches.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    private var selected: [ScanDocument] { visible.filter { selection.contains($0.id) } }

    var body: some View {
        Group {
            if let document = documents.first(where: { $0.id == opened }) {
                DocumentWorkbenchView(document: document, library: library) { opened = nil }
                    .id(document.id)
            } else {
                VStack(spacing: 0) {
                    let matches = visible
                    toolbar(matches)
                    Divider()
                    if matches.isEmpty {
                        ContentUnavailableView(query.isEmpty ? "文库为空" : "没有匹配的文档",
                                               systemImage: query.isEmpty ? "books.vertical" : "magnifyingglass",
                                               description: Text(query.isEmpty ? "在「扫描」中导入图片或 PDF，处理后存入文库。" : "换个关键词，或清除搜索查看全部文档。"))
                    } else if grid {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 16)], spacing: SilkTheme.gutter) {
                                ForEach(matches) { document in card(document) }
                            }.padding(SilkTheme.gutter)
                        }
                    } else {
                        List(matches, selection: $selection) { document in
                            HStack {
                                label(document)
                                Spacer()
                                Button("打开") { opened = document.id }.buttonStyle(.borderless)
                            }
                            .tag(document.id)
                            .contextMenu { actions(document) }
                        }
                    }
                }
            }
        }
        .background(SilkTheme.paper)
        .onChange(of: query) { selection.removeAll() }
        .alert("重命名文档", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } })) {
            TextField("标题", text: $title)
            Button("取消", role: .cancel) { rename = nil }
            Button("保存") { saveName() }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("删除所选的 \(selected.count) 份文档？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                do {
                    for document in selected { try library.delete(document) }
                    selection.removeAll()
                } catch { notice = error.localizedDescription }
            }
        } message: {
            Text("文档及其扫描页将从文库移除。")
        }
        .alert("文库", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好") { notice = nil }
        } message: { Text(notice ?? "") }
    }

    private func toolbar(_ matches: [ScanDocument]) -> some View {
        let count = matches.lazy.filter { selection.contains($0.id) }.count
        return HStack(spacing: 10) {
            LibrarySearchField(query: $query)
            Spacer()
            Button(count == matches.count && count > 0 ? "取消全选" : "全选") {
                selection = count == matches.count ? [] : Set(matches.map(\.id))
            }
            .disabled(matches.isEmpty || exporting)
            Picker("排序", selection: $sort) {
                ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.fixedSize()
            Picker("显示方式", selection: $grid) {
                Image(systemName: "square.grid.2x2").accessibilityLabel("网格").tag(true)
                Image(systemName: "list.bullet").accessibilityLabel("列表").tag(false)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            Menu {
                Button("扫描件 PDF") { export(.pdf) }
                Button("思源宋体复刻 PDF") { export(.replicaPDF) }
                Button("纯文本 TXT") { export(.text) }
                Button("原图 PNG") { export(.images) }
            } label: {
                Label(exporting ? "导出中…" : "导出 \(count) 项", systemImage: "square.and.arrow.up")
            }.fixedSize().disabled(count == 0 || exporting)
            Button("删除所选", systemImage: "trash") { confirmDelete = true }
                .labelStyle(.iconOnly).disabled(count == 0 || exporting)
        }.padding(SilkTheme.gap).background(.bar)
    }

    private func card(_ document: ScanDocument) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Button { opened = document.id } label: {
                    LibraryCover(url: document.orderedPages.first.map {
                        library.url(forRelativePath: $0.processedImagePath ?? $0.originalImagePath)
                    })
                    .frame(height: 158)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开 \(document.title)")
                Toggle("选择 \(document.title)", isOn: Binding(
                    get: { selection.contains(document.id) },
                    set: { if $0 { selection.insert(document.id) } else { selection.remove(document.id) } }
                )).toggleStyle(.checkbox).labelsHidden().padding(7)
            }
            label(document)
        }
        .padding(SilkTheme.gap)
        .background(SilkTheme.card, in: .rect(cornerRadius: SilkTheme.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: SilkTheme.cardRadius)
                .strokeBorder(selection.contains(document.id) ? SilkTheme.accent : SilkTheme.line,
                              lineWidth: selection.contains(document.id) ? 2 : 1)
                .allowsHitTesting(false)
        }
        .contextMenu { actions(document) }
    }

    private func label(_ document: ScanDocument) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(document.title).font(.headline).lineLimit(1).help(document.title)
            Text("\(document.pages.count) 页 · \(document.createdAt.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func actions(_ document: ScanDocument) -> some View {
        Button("打开") { opened = document.id }
        Button("重命名…") { title = document.title; rename = document }
        Button("删除…", role: .destructive) {
            selection = [document.id]
            confirmDelete = true
        }.disabled(exporting)
    }

    private func saveName() {
        guard let document = rename else { return }
        let previous = document.title
        document.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try library.context.save() }
        catch { document.title = previous; notice = error.localizedDescription }
        rename = nil
    }

    private func export(_ format: ScanExportFormat) {
        let jobs = selected.map { document in
            let originals = document.orderedPages.map { library.url(forRelativePath: $0.originalImagePath) }
            return MacLibraryExport.Job(title: document.title, pages: ScanExport.pages(for: document, in: library),
                                        originals: originals)
        }
        exporting = true
        Task {
            defer { exporting = false }
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "导出到此处"
            guard await panel.begin() == .OK, let destination = panel.url else { return }
            do {
                let folder = try await MacLibraryExport.write(jobs, format: format, to: destination)
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            } catch { notice = "无法导出所选文档。\n\(error.localizedDescription)" }
        }
    }
}

private struct LibraryCover: View {
    let url: URL?
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: SilkTheme.smallRadius).fill(SilkTheme.inset)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                    .padding(12)
            }
            else { Image(systemName: "doc").font(.title).foregroundStyle(.secondary) }
        }
        .clipped()
        .task(id: url) {
            image = nil
            guard let url else { return }
            let loaded = await Task.detached {
                try? ImageFile.loadThumbnail(url, maxPixelSize: 420)
            }.value
            if !Task.isCancelled { image = loaded }
        }
    }
}
