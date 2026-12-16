import LibraryKit
import SwiftData
import SwiftUI

struct LibraryView: View {
    @Environment(AppEnvironment.self) private var environment
    @Query(sort: \ScanDocument.createdAt, order: .reverse) private var documents: [ScanDocument]
    @State private var query = ""

    @State private var documentToDelete: ScanDocument?
    @State private var deleteFailed = false

    private var filtered: [ScanDocument] {
        LibraryStore.matching(documents, query: query)
    }

    var body: some View {
        Group {
            if documents.isEmpty {
                ContentUnavailableView {
                    VStack(spacing: SilkTheme.gap) {
                        PaperStudy(subject: .library, width: 148)
                        Text("还没有扫描文档").font(SilkTheme.heading)
                    }
                } description: {
                    Text("拍照扫描，或到「扫描」导入照片与 PDF。保存后可搜索标题和正文。")
                } actions: {
                    // Opens the document camera straight away; devices without it (and the simulator)
                    // get the scan tab's existing "可以从相册导入" fallback alert.
                    Button("拍照扫描", systemImage: "camera.viewfinder") { environment.router.openCamera() }
                        .buttonStyle(SilkAction())
                        .frame(maxWidth: 240)
                }
            } else {
                List(filtered) { document in
                    Section {
                        NavigationLink(value: document) { DocumentRow(document: document, query: query) }
                            .listRowBackground(SilkTheme.card)
                            .swipeActions(allowsFullSwipe: false) {
                                Button("删除", systemImage: "trash", role: .destructive) {
                                    documentToDelete = document
                                }
                            }
                    }
                }
                .listStyle(.insetGrouped)
                .listSectionSpacing(SilkTheme.gap)
                .scrollContentBackground(.hidden)
                .searchable(text: $query, prompt: "搜索标题或文字")
                .overlay {
                    if filtered.isEmpty {
                        ContentUnavailableView(
                            "没有匹配的文档", systemImage: "magnifyingglass",
                            description: Text("试试文档标题里的字或正文里的关键词。")
                        )
                    }
                }
            }
        }
        .foregroundStyle(SilkTheme.ink)
        .background(SilkTheme.paper.ignoresSafeArea())
        .confirmationDialog("删除这份扫描文档？", isPresented: Binding(
            get: { documentToDelete != nil },
            set: { if !$0 { documentToDelete = nil } }
        ), presenting: documentToDelete) { document in
            Button("删除", role: .destructive) {
                do { try environment.library.delete(document) }
                catch { deleteFailed = true }
            }
        }
        .alert("无法删除文档，请重试", isPresented: $deleteFailed) {
            Button("好", role: .cancel) {}
        }
        .navigationTitle("文库")
        .navigationDestination(for: ScanDocument.self) { DocumentDetailView(document: $0, query: query).explicitBack() }
    }
}

struct DocumentRow: View {
    @Environment(AppEnvironment.self) private var environment
    let document: ScanDocument
    var query = ""
    var stacked = false

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 14))
        layout {
            let page = document.orderedPages.first
            let path = page.map { $0.processedImagePath ?? $0.originalImagePath }
            PaperThumbnail(url: path.map { environment.library.url(forRelativePath: $0) },
                           width: stacked ? 86 : 52, height: stacked ? 112 : 68)
                .padding(.vertical, stacked ? 12 : 0)
                .frame(maxWidth: stacked ? .infinity : nil)
                .background(SilkTheme.inset, in: .rect(cornerRadius: SilkTheme.smallRadius))

            VStack(alignment: .leading, spacing: 6) {
                Text(SearchHighlight.text(document.title, query: query))
                    .font(stacked ? .subheadline.weight(.semibold) : .headline)
                    .lineLimit(stacked ? 2 : nil)
                    .minimumScaleFactor(stacked ? 0.8 : 1)
                Text("\(document.pages.count) 页 · \(document.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(SilkTheme.caption).monospacedDigit()
                    .foregroundStyle(SilkTheme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(SilkTheme.ink)
        .padding(.vertical, stacked ? 0 : 8)
        .accessibilityElement(children: .combine)
    }
}

enum SearchHighlight {
    static func text(_ source: String, query: String) -> AttributedString {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = AttributedString(source)
        guard !term.isEmpty else { return result }

        var start = source.startIndex
        while let match = source[start...].localizedStandardRange(of: term), !match.isEmpty {
            if let range = Range(match, in: result) {
                result[range].foregroundColor = SilkTheme.warningInk
                result[range].backgroundColor = SilkTheme.seam.opacity(0.20)
            }
            start = match.upperBound
        }
        return result
    }
}
