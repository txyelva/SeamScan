import ScanSewAppCore
import SharedKit
import StitchKit
import SwiftUI
import UniformTypeIdentifiers

struct StitchEditorView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.Key.stitchExportFormat) private var exportFormat = AppSettings.Default.stitchExportFormat
    @AppStorage(AppSettings.Key.deleteOriginalsAfterStitch) private var deleteOriginals = AppSettings.Default.deleteOriginalsAfterStitch
    @AppStorage(AppSettings.Key.detectFixedRegions) private var detectFixedRegions = AppSettings.Default.detectFixedRegions
    @AppStorage(AppSettings.Key.sliceHeight) private var sliceHeight = AppSettings.Default.sliceHeight

    @Bindable var model: StitchEditorModel
    var pickOtherScreenshots: (() -> Void)? = nil
    @State private var exportingFile = false
    @State private var exportDocument: LongImageDocument?
    @State private var share: ShareFiles?
    @State private var sharedURLs: [URL] = []
    @State private var originalCrop: StitchCrop?
    @State private var cropEdge = VerticalEdge.top
    @State private var isRedacting = false
    @State private var redactionKind = StitchRedaction.Kind.mosaic
    @State private var isDrawing = true
    @State private var isDetailedPreview = false

    private var isSingleImage: Bool { model.analysis?.imageSizes.count == 1 }

    private var canUseBrowseActions: Bool {
        model.canEdit && model.seamMode == .browsing && originalCrop == nil && !isRedacting
    }

    private var options: StitchOptions {
        var options = StitchOptions()
        options.detectFixedRegions = detectFixedRegions
        return options
    }

    var body: some View {
        content
            .foregroundStyle(SilkTheme.ink)
            .background(SilkTheme.paper.ignoresSafeArea())
            .safeAreaInset(edge: .top, spacing: 0) {
                if let pickOtherScreenshots {
                    Button("不是这组？手动选图", systemImage: "photo.on.rectangle", action: pickOtherScreenshots)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(.bar)
                        .disabled(model.phase == .exporting || model.seamMode != .browsing)
                }
            }
            .navigationTitle(isSingleImage ? "编辑截图" : "长图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(SilkTheme.paper, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.seamMode.focusedIndex == nil ? "关闭" : "返回") {
                        if model.seamMode.focusedIndex != nil {
                            model.finishSeamFocus()
                        } else {
                            model.closeSeamEditor()
                            dismiss()
                        }
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.phase == .exporting)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button("分享", systemImage: "square.and.arrow.up") { prepareShare() }
                        Button("存储到文件", systemImage: "folder") { prepareFile() }
                        Button(model.screenshotFrame == .plain ? "切片导出" : "切片导出（无框）", systemImage: "rectangle.split.1x2") { prepareShare(sliced: true) }
                        if model.statusBarAvailable {
                            Divider()
                            Button(
                                model.isStatusBarCleaned ? "还原状态栏" : "清理状态栏",
                                systemImage: "battery.100"
                            ) { model.toggleStatusBar() }
                        }
                    } label: {
                        Label("更多编辑与导出", systemImage: "ellipsis.circle")
                    }
                    .disabled(!canUseBrowseActions)
                    Button("存入相册") {
                        Task { await model.save(format: exportFormat, deleteOriginals: deleteOriginals, photos: environment.photos) }
                    }
                    .disabled(!canUseBrowseActions)
                }
            }
            .sheet(item: $share, onDismiss: {
                model.removeExportFiles(sharedURLs)
                sharedURLs = []
            }) { files in
                NavigationStack {
                    VStack(spacing: 16) {
                        Text(files.sliced ? "已生成 \(files.urls.count) 张切片" : "长图已就绪")
                            .font(.headline)
                        ShareLink(items: files.urls) {
                            Label(files.sliced ? "分享切片" : (isSingleImage ? "分享截图" : "分享长图"), systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SilkTheme.actionFill)
                    }
                    .padding(24)
                    .navigationTitle("分享与导出")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { share = nil }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .fileExporter(isPresented: $exportingFile, document: exportDocument,
                          contentTypes: [exportDocument?.type ?? .png], defaultFilename: isSingleImage ? "截图" : "长图") { result in
                if case .failure = result { model.notice = "无法存储长图。请检查目标文件夹的权限和剩余空间。" }
                clearFileExport()
            } onCancellation: {
                clearFileExport()
            }
            .alert(model.notice ?? "", isPresented: Binding(
                get: { model.notice != nil },
                set: { if !$0 { model.notice = nil } }
            )) {
                Button("好", role: .cancel) { model.notice = nil }
            }
            .task {
                await model.start(
                    pipeline: environment.stitchPipeline, options: options
                )
            }
            .onChange(of: model.didSave) { _, saved in
                if saved, let id = model.jobID { environment.inbox.removeJob(id) }
            }
    }

    private func prepareFile() {
        Task {
            let format = exportFormat
            if let urls = await model.prepareShare(format: exportFormat), let url = urls.first {
                exportDocument = LongImageDocument(url: url, type: format.utType)
                exportingFile = true
            }
        }
    }

    private func clearFileExport() {
        if let exportDocument { model.removeExportFiles([exportDocument.url]) }
        exportDocument = nil
    }

    private func prepareShare(sliced: Bool = false) {
        Task {
            if let urls = await model.prepareShare(format: exportFormat, sliceHeight: sliced ? sliceHeight : nil) {
                sharedURLs = urls
                share = ShareFiles(urls: urls, sliced: sliced)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView(model.isVideo ? "正在读取录屏…" : "正在读取截图…")
        case .analyzing(let progress):
            ProgressView(model.isVideo ? "正在转换长图…" : "正在寻找重叠部分…", value: progress)
                .padding(40)
        case .editing, .exporting:
            if let renderer = model.previewRenderer, let plan = model.plan {
                VStack(spacing: 0) {
                    if model.lowConfidenceCount > 0, model.seamMode == .browsing,
                       originalCrop == nil, !isRedacting {
                        uncertaintyBanner
                    }
                    StitchPreview(
                        renderer: renderer, plan: plan, model: model,
                        cropEdge: originalCrop == nil ? nil : cropEdge,
                        drawing: isRedacting && isDrawing ? redactionKind : nil,
                        detailed: $isDetailedPreview
                    )
                    .disabled(!model.canEdit)
                    .overlay(alignment: .bottom) {
                        if model.seamMode.focusedIndex != nil, model.draggedSeam == nil {
                            Text("按住线的一侧，上下拖动图片")
                                .font(SilkTheme.caption.weight(.medium))
                                .foregroundStyle(SilkTheme.ink)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(SilkTheme.card, in: .capsule)
                                .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                                .padding(.bottom, SilkTheme.gap)
                                .allowsHitTesting(false)
                        }
                    }

                    if let originalCrop {
                        StitchCropControls(
                            crop: model.crop, height: model.uncroppedHeight, edge: $cropEdge,
                            update: { model.setCrop($0) },
                            cancel: {
                                model.setCrop(originalCrop)
                                self.originalCrop = nil
                            },
                            finish: { self.originalCrop = nil }
                        )
                    } else if isRedacting {
                        StitchRedactionControls(
                            kind: $redactionKind, drawing: $isDrawing, canUndo: !model.redactions.isEmpty,
                            undo: model.undoRedaction, finish: { isRedacting = false }
                        )
                    } else {
                        if model.hasSideRails, model.seamMode == .browsing {
                            sideRailBar
                        }
                        seamAndBrowseToolbar
                    }
                }
                .overlay {
                    if model.phase == .exporting {
                        ProgressView("正在导出…")
                            .padding(20)
                            .background(.regularMaterial, in: .rect(cornerRadius: 16))
                    }
                }
            }
        case .failed(let message):
            ContentUnavailableView("没能拼接", systemImage: "exclamationmark.triangle", description: Text(message))
        }
    }

    @ViewBuilder
    private var uncertaintyBanner: some View {
        let title = "有 \(model.lowConfidenceCount) 处需要确认"
        VStack(spacing: 4) {
            if model.canOpenSeamEditor {
                Button {
                    model.openSeamEditor(revealFirstUncertain: true)
                } label: {
                    HStack {
                        Label(title, systemImage: "exclamationmark.circle.fill")
                        Image(systemName: "chevron.forward")
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("打开第一处待确认的拼缝")
            } else {
                Label(title, systemImage: "exclamationmark.circle.fill")
                if !model.redactions.isEmpty {
                    Text("撤销打码后可调整拼缝。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .font(.subheadline.weight(.semibold))
        .frame(maxWidth: .infinity, minHeight: 44)
        .foregroundStyle(SilkTheme.warningInk)
        .background(SilkTheme.seam.opacity(0.12), in: .rect(cornerRadius: SilkTheme.smallRadius))
        .overlay { RoundedRectangle(cornerRadius: SilkTheme.smallRadius).strokeBorder(SilkTheme.seam.opacity(0.4)) }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    /// 只在检测到固定侧栏（Duo 外屏竖排导航、iPad 侧边栏）时出现；普通竖屏截图看不到。
    private var sideRailBar: some View {
        HStack(spacing: 10) {
            Label("侧栏", systemImage: model.sideRails.left != nil && model.sideRails.right == nil ? "sidebar.left" : "sidebar.right")
                .labelStyle(.titleAndIcon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SilkTheme.secondary)
                .fixedSize()
                .accessibilityHidden(true)
            Picker("侧栏", selection: Binding(get: { model.railMode }, set: { model.setRailMode($0) })) {
                Text("单份侧栏").tag(SideRailMode.singleChrome)
                Text("裁去侧栏").tag(SideRailMode.cropRail)
                Text("原样").tag(SideRailMode.keepOriginal)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("stitch.sideRail")
            .accessibilityHint("单份侧栏只保留一份状态和导航；裁去侧栏只留中间内容；原样保留每张截图的侧栏")
        }
        .disabled(!canUseBrowseActions)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassBar()
        .padding(.horizontal, 12)
        .padding(.top, 5)
    }

    private var finishSeamButton: some View {
        Button(action: model.closeSeamEditor) {
            Text("完成").foregroundStyle(.white)
        }
        .buttonStyle(.borderedProminent)
        .tint(SilkTheme.actionFill)
        .accessibilityHint("退出拼缝编辑")
    }

    private var seamAndBrowseToolbar: some View {
        HStack(spacing: 8) {
            switch model.seamMode {
            case .browsing:
                if model.plan?.seams.isEmpty == false {
                    Button("调拼缝", systemImage: "arrow.up.and.down") { model.openSeamEditor() }
                        .buttonStyle(SilkAction(height: 44, cornerRadius: 22))
                        .disabled(!model.canOpenSeamEditor)
                }
                Menu {
                    ScreenshotFramePicker(model: model)
                } label: {
                    if model.plan?.seams.isEmpty == true {
                        Label(model.screenshotFrame == .plain ? "加外框" : model.screenshotFrame.title,
                              systemImage: "rectangle.inset.filled")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        Image(systemName: model.screenshotFrame == .plain ? "rectangle.inset.filled" : "checkmark.rectangle.fill")
                            .frame(width: 44, height: 44)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("截图外框")
                .accessibilityValue(model.screenshotFrame.title)
                .disabled(!canUseBrowseActions)

                Button("裁剪首尾", systemImage: "crop") {
                    cropEdge = .top
                    originalCrop = model.crop
                }
                .buttonStyle(SilkIconButton())
                .disabled(!canUseBrowseActions || model.uncroppedHeight <= 1)

                Button("打码", systemImage: "square.grid.3x3") {
                    isDrawing = true
                    isRedacting = true
                }
                .buttonStyle(SilkIconButton())
                .disabled(!canUseBrowseActions)

                Button(isDetailedPreview ? "缩回适宽" : "放大预览",
                       systemImage: isDetailedPreview ? "minus.magnifyingglass" : "plus.magnifyingglass") {
                    isDetailedPreview.toggle()
                }
                .buttonStyle(SilkIconButton())
            case .overview:
                VStack(alignment: .leading, spacing: 3) {
                    Text("已显示 \(model.plan?.seams.count ?? 0) 条拼缝")
                        .font(.subheadline.weight(.semibold))
                    Text("选一条橙色虚线，再拖动上方或下方的图片")
                        .font(.caption)
                        .foregroundStyle(SilkTheme.secondary)
                }
                .padding(.leading, 6)
                Spacer()
                finishSeamButton
            case .focused(let index):
                Button("撤销", systemImage: "arrow.uturn.backward") { model.undoSeamAdjustment(index) }
                    .buttonStyle(SilkIconButton(titled: true))
                    .disabled(!model.canUndoSeamAdjustment(index) || model.draggedSeam != nil)
                Button("恢复自动", systemImage: "arrow.counterclockwise") { model.resetSeam(index) }
                    .buttonStyle(SilkIconButton(titled: true))
                    .disabled(!model.isSeamAdjusted(index) || model.draggedSeam != nil)
                Spacer()
                finishSeamButton
            }
        }
        .font(SilkTheme.tool)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .padding(6)
        .glassBar()
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    private struct ShareFiles: Identifiable {
        let id = UUID()
        let urls: [URL]
        let sliced: Bool
    }
}


private nonisolated struct LongImageDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.png, .jpeg, .heic]
    let url: URL
    let type: UTType

    init(url: URL, type: UTType) {
        self.url = url
        self.type = type
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url)
    }
}
