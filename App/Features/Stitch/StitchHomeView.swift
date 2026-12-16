import ScanSewAppCore
import Photos
import PhotosUI
import SharedKit
import StitchKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct StitchHomeView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSettings.Key.lastHandledScreenshot) private var lastHandledScreenshot = ""
    @AppStorage(AppSettings.Key.lastHandledScreenshotGroup) private var lastHandledScreenshotGroup = ""
    @AppStorage(AppSettings.Key.detectFixedRegions) private var detectFixedRegions = AppSettings.Default.detectFixedRegions
    @State private var suggestedScreenshots: [String] = []
    @State private var lastAttempt: Probe?
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var pickedVideo: PhotosPickerItem?
    @State private var pickingScreenshots = false
    @State private var pickingVideo = false
    @State private var showingCaptureGuide = false
    @State private var pickAfterClosingPreview = false
    @State private var editor: StitchEditorModel?
    @State private var pickingFiles = false
    @State private var importingFiles = false
    @State private var fileImportError: String?
    @State private var discardJob: UUID?

    private var pickerIsOpen: Bool { pickingScreenshots || pickingVideo || pickingFiles || importingFiles }

    private var observingScreenshots: Bool {
        scenePhase == .active && environment.router.selectedTab == .stitch && editor == nil
            && !pickerIsOpen && !showingCaptureGuide && !pickAfterClosingPreview && discardJob == nil
            && environment.router.pendingStitchJobID == nil && environment.router.pendingScreenshots == nil
    }

    @ViewBuilder
    private var photoPickerHost: some View {
        if MacInlinePhotosPicker.isEnabled {
            stitchList
                .macInlinePhotosPicker(
                    isPresented: $pickingScreenshots, selection: $pickedItems, initial: [],
                    title: "选截图", confirmation: { $0.isEmpty ? nil : $0.count == 1 ? "编辑截图" : "拼接 (\($0.count))" }
                ) { draft in
                    PhotosPicker(selection: draft, maxSelectionCount: 300, selectionBehavior: .continuousAndOrdered,
                                 matching: .screenshots, preferredItemEncoding: .current,
                                 photoLibrary: PHPhotoLibrary.shared()) {
                        Text("选截图")
                    }
                }
                .macInlineSinglePhotoPicker(
                    isPresented: $pickingVideo, selection: $pickedVideo,
                    title: "选录屏", matching: .videos
                )
        } else {
            stitchList
                .photosPicker(isPresented: $pickingScreenshots, selection: $pickedItems, maxSelectionCount: 300,
                              selectionBehavior: .ordered, matching: .screenshots, preferredItemEncoding: .current,
                              photoLibrary: PHPhotoLibrary.shared())
                .photosPicker(isPresented: $pickingVideo, selection: $pickedVideo, matching: .videos,
                              preferredItemEncoding: .current)
        }
    }

    var body: some View {
        photoPickerHost
            .navigationTitle("长图")
            .navigationDestination(isPresented: $showingCaptureGuide) { ScrollCaptureGuideView().explicitBack() }
            .task(id: observingScreenshots) {
                guard observingScreenshots else { return }
                let changes = environment.photos.screenshotChanges()
                await updateScreenshotSuggestion()
                for await _ in changes {
                    await updateScreenshotSuggestion()
                }
            }
            .task(id: pickerIsOpen) {
                guard !pickerIsOpen else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                openPendingJob()
            }
            .onChange(of: pickedItems) { _, items in
                guard !items.isEmpty else { return }
                if !suggestedScreenshots.isEmpty,
                   Set(suggestedScreenshots).isSubset(of: Set(items.compactMap(\.itemIdentifier))) {
                    acknowledgeScreenshots()
                }
                editor = StitchEditorModel(items: items, photos: environment.photos)
                pickedItems = []
            }
            .onChange(of: pickedVideo) { _, item in
                guard let item else { return }
                editor = StitchEditorModel(video: item)
                pickedVideo = nil
            }
            .onChange(of: environment.router.pendingScreenshots, initial: true) { _, _ in
                openPendingJob()
            }
            .onChange(of: environment.router.pendingStitchJobID, initial: true) { _, _ in
                openPendingJob()
            }
            .confirmationDialog("删除这份待编辑长图？", isPresented: Binding(
                get: { discardJob != nil },
                set: { if !$0 { discardJob = nil } }
            ), titleVisibility: .visible, presenting: discardJob) { id in
                Button("删除", role: .destructive) { environment.inbox.removeJob(id) }
                Button("取消", role: .cancel) {}
            }
            .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.image, .folder], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): _ = importFiles(urls)
                case .failure(let error): fileImportError = LocalDocumentImport.message(for: error)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in importFiles(urls) }
            .alert("无法导入文件", isPresented: Binding(
                get: { fileImportError != nil },
                set: { if !$0 { fileImportError = nil } }
            )) {
                Button("好", role: .cancel) { fileImportError = nil }
            } message: {
                Text(fileImportError ?? "")
            }
            #if DEBUG
            .task {
                if ProcessInfo.processInfo.environment["SCANSEW_BUILD18_EDITOR"] == "1", editor == nil {
                    do {
                        let fixture = try makeAcceptanceInputs()
                        let imported = try await LocalDocumentImport.prepare(fixture.images, allowsPDF: false, minimum: 2)
                        withExtendedLifetime(fixture) {}
                        editor = StitchEditorModel(input: .imported(imported))
                    } catch { fileImportError = LocalDocumentImport.message(for: error) }
                }
            }
            #endif
            .fullScreenCover(item: $editor, onDismiss: editorDidClose, content: editorScreen)
    }

    private var stitchList: some View {
        List {
            Section {
                BrandHeader()
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
            }

            let pending = PendingStitchJobs.split(environment.inbox.jobs)
            if let pinned = pending.pinned {
                Section {
                    jobRow(pinned, pinned: true)
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    StudyHeader(subject: .stitch, title: "截图拼接",
                                detail: "多张按拍摄时间拼接，无时间时按选择顺序。单张可加框、裁剪或打码。")
                    Button { pickingScreenshots = true } label: {
                        Label("选截图拼接", systemImage: "rectangle.stack.badge.plus")
                    }
                    .buttonStyle(SilkAction(height: 54))
                }
                .padding(SilkTheme.gutter)
                .paperCard(cornerRadius: SilkTheme.listCornerRadius, elevated: false)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if !suggestedScreenshots.isEmpty {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        PaperThumbnail(url: nil, width: 38, height: 58, symbol: "rectangle.stack")
                        VStack(alignment: .leading, spacing: 10) {
                            Text("检测到 \(suggestedScreenshots.count) 张新截图")
                                .font(.headline)
                            HStack {
                                Button {
                                    let ids = suggestedScreenshots
                                    acknowledgeScreenshots()
                                    editor = StitchEditorModel(screenshotIDs: ids, photos: environment.photos)
                                } label: {
                                    Text("拼接这 \(suggestedScreenshots.count) 张")
                                }
                                .buttonStyle(SilkAction(height: 44, cornerRadius: 22))
                                Button(action: acknowledgeScreenshots) { Text("略过").frame(minWidth: 44, minHeight: 44) }
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(SilkTheme.secondary)
                            }
                            .controlSize(.regular)
                        }
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(SilkTheme.card)
                }
            }

            if !pending.others.isEmpty {
                Section("更早的待编辑") {
                    ForEach(pending.others, id: \.id) { job in jobRow(job, pinned: false) }
                }
            }

            Section("更多方式") {
                Button { pickingFiles = true } label: {
                    ImportLabel(title: "从文件或文件夹导入", detail: "选择图片或整个截图文件夹", icon: "folder")
                }
                .disabled(importingFiles)
                .listRowBackground(SilkTheme.card)
                if importingFiles { ProgressView("正在导入图片…") }

                Button { pickingVideo = true } label: {
                    ImportLabel(title: "录屏转长图", detail: "从录屏自动抽取画面", icon: "video")
                }
                .accessibilityLabel("录屏转长图")
                .accessibilityHint("从录屏自动抽取画面")
                .listRowBackground(SilkTheme.card)
                .listRowSeparatorTint(SilkTheme.line)
                Button { showingCaptureGuide = true } label: {
                    ImportLabel(title: "滚动截长图", detail: "边滚动，边记录屏幕", icon: "record.circle")
                }
                .accessibilityLabel("滚动截长图")
                .accessibilityHint("边滚动，边记录屏幕")
                .listRowBackground(SilkTheme.card)
                .listRowSeparatorTint(SilkTheme.line)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(SilkTheme.gutter)
        .scrollContentBackground(.hidden)
        .foregroundStyle(SilkTheme.ink)
        .background(SilkTheme.paper.ignoresSafeArea())
        .toolbarVisibility(.hidden, for: .navigationBar)
    }

    /// One pending inbox job. The pinned variant is the newest job, shown above the main action
    /// in place of the old "有待编辑的长图" alert.
    private func jobRow(_ job: InboxJob, pinned: Bool) -> some View {
        Button {
            editor = StitchEditorModel(input: .inbox(job.id.uuidString, load: environment.inbox.loadJob))
        } label: {
            HStack(spacing: 14) {
                PaperThumbnail(url: job.images.first, width: pinned ? 44 : 38, height: pinned ? 66 : 58,
                               symbol: "rectangle.stack")
                VStack(alignment: .leading, spacing: 4) {
                    if pinned {
                        Text("待编辑")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SilkTheme.accent)
                    }
                    Text(job.manifest.kind == .broadcastKeyframes ? "滚动截图" : "分享来的截图")
                        .font(.headline)
                    Text("\(job.images.count) 张 · \(job.manifest.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(SilkTheme.secondary)
                }
                Spacer()
                if pinned {
                    Text("继续编辑")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SilkTheme.accent)
                }
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(pinned ? SilkTheme.accent : SilkTheme.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(pinned ? "打开最新的待编辑长图" : "")
        .listRowBackground(SilkTheme.card)
        .listRowSeparatorTint(SilkTheme.line)
        .swipeActions(allowsFullSwipe: false) {
            Button("删除", role: .destructive) { discardJob = job.id }
        }
    }

    private func editorScreen(_ model: StitchEditorModel) -> some View {
        NavigationStack {
            if model.isAutomaticPreview {
                StitchEditorView(model: model, pickOtherScreenshots: { pickOtherScreenshots() })
            } else {
                StitchEditorView(model: model)
            }
        }
    }

    @discardableResult
    private func importFiles(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, !importingFiles, editor == nil else { return false }
        importingFiles = true
        Task {
            defer { importingFiles = false }
            do {
                let imported = try await LocalDocumentImport.prepare(urls, allowsPDF: false)
                editor = StitchEditorModel(input: .imported(imported))
            } catch {
                fileImportError = LocalDocumentImport.message(for: error)
            }
        }
        return true
    }

    private func updateScreenshotSuggestion() async {
        let recent = await environment.photos.recentScreenshotBurst()
        guard !Task.isCancelled, observingScreenshots else { return }
        let ids = unhandled(in: recent)
        suggestedScreenshots = ids
        guard environment.photos.canOpenRecentStitchAutomatically, !ids.isEmpty else {
            lastAttempt = nil
            return
        }
        let probe = Probe(ids: ids, detectsFixedRegions: detectFixedRegions)
        guard probe != lastAttempt else { return }
        do {
            var options = StitchOptions()
            options.detectFixedRegions = probe.detectsFixedRegions
            let preview = try await StitchRecentPreview.prepare(
                ids: ids, photos: environment.photos, pipeline: environment.stitchPipeline, options: options
            )
            let latest = await environment.photos.recentScreenshotBurst()
            guard !Task.isCancelled, observingScreenshots, environment.photos.canOpenRecentStitchAutomatically,
                  probe.detectsFixedRegions == detectFixedRegions, unhandled(in: latest) == ids else { return }
            lastAttempt = probe
            guard let preview else { return }
            acknowledgeScreenshots()
            editor = StitchEditorModel(automatic: preview)
        } catch {
            // Leave the existing screenshot suggestion available after any failed automatic probe.
            guard !Task.isCancelled, observingScreenshots else { return }
            lastAttempt = environment.photos.canOpenRecentStitchAutomatically ? probe : nil
        }
    }

    private func unhandled(in recent: [String]) -> [String] {
        PhotoImport.newScreenshotGroup(recent, after: lastHandledScreenshot, handledGroup: lastHandledScreenshotGroup)
    }

    private func acknowledgeScreenshots() {
        if let newest = suggestedScreenshots.last {
            lastHandledScreenshot = newest
            lastHandledScreenshotGroup = PhotoImport.recordingScreenshotGroup(suggestedScreenshots, after: lastHandledScreenshotGroup)
        }
        suggestedScreenshots = []
    }

    private func pickOtherScreenshots() {
        pickAfterClosingPreview = true
        editor = nil
    }

    private func editorDidClose() {
        if pickAfterClosingPreview {
            pickingScreenshots = true
            pickAfterClosingPreview = false
        } else {
            openPendingJob()
        }
    }

    private func openPendingJob() {
        guard editor == nil, !pickerIsOpen, !pickAfterClosingPreview else { return }
        if let id = environment.router.pendingStitchJobID {
            environment.router.pendingStitchJobID = nil
            editor = StitchEditorModel(input: .inbox(id, load: environment.inbox.loadJob))
        } else if let ids = environment.router.pendingScreenshots {
            environment.router.pendingScreenshots = nil
            editor = StitchEditorModel(screenshotIDs: ids, photos: environment.photos)
        }
    }

    #if DEBUG
    private func makeAcceptanceInputs() throws -> LocalDocumentImport {
        let workspace = try StitchWorkspace()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let page = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 1500), format: format).image { context in
            UIColor.systemBackground.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 1500))
            for index in 0..<18 {
                let y = index * 80
                UIColor(hue: CGFloat(index * 19 % 53) / 53, saturation: 0.5, brightness: 0.65, alpha: 1).setFill()
                context.fill(CGRect(x: 28 + index * 31 % 131, y: y + 12, width: 290 + index * 39 % 100, height: 28))
                ("本地文件验收 · \(index + 1)" as NSString).draw(at: CGPoint(x: 48, y: y + 49), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 18), .foregroundColor: UIColor.label
                ])
            }
        }
        guard let source = page.cgImage else { throw StitchError.renderFailed }
        let images = try [0, 380].enumerated().map { index, top in
            let url = workspace.url.appending(path: "\(index + 1).png")
            guard let image = source.cropping(to: CGRect(x: 0, y: top, width: 600, height: 900)) else {
                throw StitchError.renderFailed
            }
            try ImageFile.write(image, to: url, format: .png)
            return url
        }
        return LocalDocumentImport(workspace: workspace, images: images)
    }
    #endif

    private struct Probe: Equatable {
        let ids: [String]
        let detectsFixedRegions: Bool
    }
}
