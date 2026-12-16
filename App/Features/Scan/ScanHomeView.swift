import ScanSewAppCore
import LibraryKit
import PhotosUI
import ScanKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ScanHomeView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AppEnvironment.self) private var environment
    @AppStorage(AppSettings.Key.scanDefaultFilter) private var defaultFilter = AppSettings.Default.scanDefaultFilter
    @Query(sort: \ScanDocument.createdAt, order: .reverse) private var documents: [ScanDocument]
    @State private var camera: ScanCameraModel?
    @State private var showingUnsupported = false
    @State private var review: ScanReviewModel?
    @State private var pendingReview: ScanReviewModel?
    @State private var pickingPhoto = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var importedScan: ImportedScan?
    @State private var loadingPhoto = false
    @State private var pickingFiles = false
    @State private var importingFiles = false
    @State private var fileImportError: String?
    @State private var importFailed = false

    @ViewBuilder
    private var photoImportButton: some View {
        if MacInlinePhotosPicker.isEnabled {
            Button { pickingPhoto = true } label: { photoImportLabel }
                .macInlineSinglePhotoPicker(
                    isPresented: $pickingPhoto, selection: $pickedPhoto,
                    title: "选照片", matching: .images
                )
        } else {
            PhotosPicker(selection: $pickedPhoto, matching: .images, preferredItemEncoding: .current) {
                photoImportLabel
            }
        }
    }

    nonisolated private var photoImportLabel: some View {
        ImportLabel(title: "从相册导入", detail: "选择一张文档或书页照片", icon: "photo.on.rectangle")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SilkTheme.gutter) {
                VStack(alignment: .leading, spacing: 14) {
                    StudyHeader(subject: .scan, title: "文档扫描",
                                detail: "连续拍摄单页或跨页，去阴影、压平书页，导出可搜索的 PDF。")
                    Button(action: openCamera) {
                        Label("拍照扫描", systemImage: "camera.viewfinder")
                    }
                    .buttonStyle(SilkAction(height: 54))
                    .disabled(loadingPhoto || importingFiles)
                }
                .padding(SilkTheme.gutter)
                .paperCard(cornerRadius: SilkTheme.listCornerRadius, elevated: false)

                VStack(spacing: SilkTheme.rhythm) {
                    photoImportButton
                        .accessibilityLabel("从相册导入")
                        .accessibilityHint("选择一张文档或书页照片")
                    Divider().padding(.leading, 46)
                    Button { pickingFiles = true } label: {
                        ImportLabel(title: "从文件或文件夹导入", detail: "多选图片、PDF 或整个文件夹", icon: "folder")
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, SilkTheme.gutter)
                .padding(.vertical, SilkTheme.gap)
                .paperCard(cornerRadius: SilkTheme.listCornerRadius, elevated: false)
                .disabled(loadingPhoto || importingFiles)
                if importingFiles { ProgressView("正在导入文档…") }
                if loadingPhoto { ProgressView("正在读取照片…") }
                recentScans
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
        .foregroundStyle(SilkTheme.ink)
        .background(SilkTheme.paper.ignoresSafeArea())
        .onChange(of: environment.router.pendingCamera, initial: true) { _, request in
            guard request != nil else { return }
            environment.router.pendingCamera = nil
            openCamera()
        }
        #if DEBUG
        .task { await runCameraDemoIfNeeded() }
        #endif
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.image, .folder, .pdf], allowsMultipleSelection: true) { result in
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
        .navigationTitle("扫描")
        .navigationDestination(for: ScanDocument.self) { DocumentDetailView(document: $0).explicitBack() }
        .fullScreenCover(item: $camera, onDismiss: {
            review = pendingReview
            pendingReview = nil
        }) { model in
            ScanCameraView(
                model: model,
                onFinish: { captures in
                    if !captures.isEmpty {
                        pendingReview = ScanReviewModel(captures: captures, defaultFilter: defaultFilter)
                    }
                    camera = nil
                },
                onCancel: { camera = nil }
            )
        }
        .sheet(item: $importedScan, onDismiss: {
            review = pendingReview
            pendingReview = nil
        }) { draft in
            NavigationStack {
                DocumentCropView(draft: draft) { corrected in
                    pendingReview = ScanReviewModel(pageCount: 1, defaultFilter: defaultFilter) { _ in
                        UIImage(cgImage: corrected)
                    }
                    importedScan = nil
                }
            }
            .environment(\.colorScheme, .dark)
        }
        .task(id: pickedPhoto) {
            guard let pickedPhoto else { return }
            await importPhoto(pickedPhoto)
        }
        .sheet(item: $review) { model in
            NavigationStack { ScanReviewView(model: model) }
                .environment(\.colorScheme, .dark)
        }
        .alert("无法读取照片", isPresented: $importFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请确认照片已保存在设备上，或选择另一张。")
        }
        .alert("此设备没有可用的相机", isPresented: $showingUnsupported) {
            Button("好", role: .cancel) {}
        } message: {
            Text("可以从相册导入文档照片。拍照扫描需要使用 iPhone。")
        }
    }

    #if DEBUG
    /// 模拟器验收：`-ScanSewOpenCamera` 直接打开相机；`-ScanSewDemoReviewCrop` 自动拍一张进审片并打开裁边；
    /// `-ScanSewDemoPolish` 两张「床单上歪着、拇指压边」的书页照片直接进审片。
    private func runCameraDemoIfNeeded() async {
        guard CameraDemo.isEnabled, camera == nil, review == nil else { return }
        if CameraDemo.opensPolishReview {
            // 整张照片直接进审片（和从相册导入一样，没有检测四角）：摆正、去手指、净边全靠整页修整
            let photo = UIImage(cgImage: CameraDemo.renderPolishScene())
            review = ScanReviewModel(pageCount: 2, defaultFilter: defaultFilter) { _ in photo }
        } else if CameraDemo.opensReviewCrop {
            let model = ScanCameraModel(source: DemoScanCameraSource(), mode: CameraDemo.initialMode, autoCapture: false)
            await model.start()
            await model.capture()
            model.stop()
            guard !model.captures.isEmpty else { return }
            review = ScanReviewModel(captures: model.captures, defaultFilter: defaultFilter)
        } else if CameraDemo.opensCameraOnLaunch {
            openCamera()
        }
    }
    #endif

    private var recentScans: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最近扫描")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if documents.isEmpty {
                Label("拍摄或导入第一份文档后，可在这里继续阅读。", systemImage: "doc.text")
                    .font(.subheadline)
                    .foregroundStyle(SilkTheme.secondary)
                    .padding(.vertical, 8)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12),
                                          count: typeSize.isAccessibilitySize ? 1 : 2),
                          alignment: .leading, spacing: 12) {
                    ForEach(documents.prefix(5)) { document in
                        NavigationLink(value: document) {
                            DocumentRow(document: document, stacked: true)
                                .padding(12)
                                .paperCard(elevated: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @discardableResult
    private func importFiles(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, !importingFiles, !loadingPhoto, camera == nil, review == nil, importedScan == nil else { return false }
        importingFiles = true
        Task {
            defer { importingFiles = false }
            do {
                let imported = try await LocalDocumentImport.prepare(urls, allowsPDF: true, minimum: 1)
                review = ScanReviewModel(pageCount: imported.images.count, defaultFilter: defaultFilter) { index in
                    UIImage(contentsOfFile: imported.images[index].path) ?? UIImage()
                }
            } catch {
                fileImportError = LocalDocumentImport.message(for: error)
            }
        }
        return true
    }

    private func importPhoto(_ item: PhotosPickerItem) async {
        loadingPhoto = true
        defer {
            loadingPhoto = false
            if pickedPhoto == item { pickedPhoto = nil }
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                importFailed = true
                return
            }
            let draft = try await ImportedScan.prepare(from: data)
            try Task.checkCancellation()
            importedScan = draft
        } catch {
            if !Task.isCancelled { importFailed = true }
        }
    }

    private func openCamera() {
        if let source = Self.makeCameraSource() {
            camera = ScanCameraModel(source: source, mode: Self.initialCameraMode)
        } else {
            showingUnsupported = true
        }
    }

    private static var initialCameraMode: ScanCaptureMode {
        #if DEBUG
        CameraDemo.initialMode
        #else
        .singlePage
        #endif
    }

    /// 真机用 AVFoundation；没有相机（模拟器）时只在调试版的演示模式下用合成帧代替。
    private static func makeCameraSource() -> (any ScanCameraSource)? {
        #if DEBUG
        if CameraDemo.isEnabled { return DemoScanCameraSource() }
        #endif
        return AVScanCameraSource.hasCamera ? AVScanCameraSource() : nil
    }
}
