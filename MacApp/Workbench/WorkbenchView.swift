import LibraryKit
import ScanSewAppCore
import StitchKit
import SwiftUI

@MainActor @Observable
final class WorkbenchStitchRoute {
    struct Request {
        let model: StitchEditorModel
        let originals: [ScreenshotFolderWatcher.Entry]
    }

    var request: Request?
}

struct WorkbenchView: View {
    let capture: CaptureCoordinator
    let route: WorkbenchStitchRoute
    @State private var originals: [ScreenshotFolderWatcher.Entry] = []
    @State private var confirmTrash = false
    @State private var savedModelID: UUID?
    @AppStorage(AppSettings.Key.detectFixedRegions) private var detectFixedRegions = AppSettings.Default.detectFixedRegions
    @State private var selection: Page? = {
        #if DEBUG
        if MacM3Fixture.enabled { return .library }
        #endif
        return .longImage
    }()
    @State private var model: StitchEditorModel?
    @State private var dropError = false
    @State private var scan: ScanReviewModel = {
        let model = ScanReviewModel(pageCount: 0, defaultFilter: .enhanced) { _ in nil }
        model.setUnifiedBookLayout(false)
        return model
    }()
    @State private var savedScan: ScanDocument?

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $selection) { page in
                Label(page.rawValue, systemImage: page.symbol)
                    .font(.body.weight(.medium))
                    .frame(minHeight: 32)
                    .tag(page)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 144, ideal: 164, max: 210)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: SilkTheme.rhythm) {
                    Image(.flowMark).resizable().frame(width: 26, height: 26)
                        .clipShape(.rect(cornerRadius: 7))
                        .accessibilityHidden(true)
                    Text("SeamScan").font(.headline)
                    Spacer(minLength: 0)
                }
                .padding(14)
            }
        } detail: {
            switch selection ?? .longImage {
            case .longImage:
                StitchWorkbenchView(model: $model, importURLs: { _ = open($0) }) { savedModelID = $0 }
                    .safeAreaInset(edge: .bottom) {
                        if let model, savedModelID == model.id, !originals.isEmpty {
                            Button("将原图移到废纸篓…", systemImage: "trash") { confirmTrash = true }
                                .padding(8)
                        }
                    }
            case .scan:
                ScanWorkbenchView(model: scan, savedDocument: $savedScan)
            case .history:
                CaptureHistoryView(capture: capture, stitch: openHistory)
            case .library:
                LibraryWorkspace()
            }
        }
        .frame(minWidth: 820, minHeight: 480)
        .dropDestination(for: URL.self) { urls, _ in
            guard selection != .scan, selection != .library else { return false }
            return open(urls.filter(\.isFileURL))
        }
        .onChange(of: route.request?.model.id, initial: true) {
            guard let request = route.request else { return }
            model = request.model
            originals = request.originals
            selection = .longImage
            route.request = nil
        }
        .confirmationDialog("将用于拼接的 \(originals.count) 张原图移到废纸篓？", isPresented: $confirmTrash) {
            Button("移到废纸篓", role: .destructive) {
                do {
                    try capture.screenshotFolder.trash(originals)
                    originals = []
                } catch {
                    model?.notice = "未能移走全部原图。请检查原图和废纸篓。"
                }
            }
        }
        .task(id: model?.id) {
            var options = StitchOptions()
            options.detectFixedRegions = detectFixedRegions
            await model?.start(pipeline: StitchPipeline(), options: options)
        }
        .alert("请选择图片、截图文件夹或一段录屏。", isPresented: $dropError) {
            Button("好", role: .cancel) {}
        }
    }

    @discardableResult
    private func open(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, model?.phase != .exporting else { return false }
        let movies = urls.filter(LocalVideoImport.accepts)
        guard movies.isEmpty || urls.count == 1 else { dropError = true; return false }
        originals = []
        model = StitchEditorModel(input: movies.first.map(StitchInput.videoURL) ?? .localFiles(urls))
        selection = .longImage
        return true
    }

    private func openHistory(_ entries: [CaptureHistory.Entry]) {
        originals = []
        model = StitchEditorModel(input: .imageLoader { directory in
            let images = try await Self.copyInOrder(entries.map(\.url), to: directory)
            return withExtendedLifetime(entries) { images }
        })
        selection = .longImage
    }

    @concurrent
    private static func copyInOrder(_ urls: [URL], to directory: URL) async throws -> [PickedImage] {
        try urls.enumerated().map { index, source in
            try Task.checkCancellation()
            let target = directory.appending(path: "\(index).png")
            try FileManager.default.copyItem(at: source, to: target)
            return PickedImage(fileURL: target, assetIdentifier: nil)
        }
    }

    private enum Page: String, CaseIterable, Identifiable {
        case longImage = "截图与长图"
        case scan = "扫描"
        case library = "文库"
        case history = "历史"

        var id: Self { self }

        var symbol: String {
            switch self {
            case .longImage: "rectangle.portrait"
            case .scan: "doc.viewfinder"
            case .library: "books.vertical"
            case .history: "clock"
            }
        }
    }
}
