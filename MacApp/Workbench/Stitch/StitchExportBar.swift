import AppKit
import ScanSewAppCore
import SharedKit
import SwiftUI
import StitchKit
import UniformTypeIdentifiers

struct StitchExportBar: View {
    let model: StitchEditorModel
    let onSaved: () -> Void
    @AppStorage(AppSettings.Key.stitchExportFormat) private var format = AppSettings.Default.stitchExportFormat
    @AppStorage(AppSettings.Key.sliceHeight) private var sliceHeight = AppSettings.Default.sliceHeight
    @State private var configuringSlices = false
    @State private var heightText = ""
    @State private var feedback: String?
    private var imageName: String { model.analysis?.imageSizes.count == 1 ? "截图" : "长图" }
    @State private var thumbnail: CGImage?
    @State private var working = false

    var body: some View {
        HStack(spacing: 10) {
            Button("拷贝", systemImage: "document.on.document") { run(copy) }
            Menu("存储 · \(format.fileExtension.uppercased())", systemImage: "square.and.arrow.down") {
                Picker("格式", selection: $format) {
                    Text("PNG").tag(ImageFormat.png)
                    Text("JPG").tag(ImageFormat.jpeg)
                    Text("HEIC").tag(ImageFormat.heic)
                }
                Button("存储整图…") { run(save) }
                    .keyboardShortcut("s")
            }
            Button("切片", systemImage: "rectangle.split.1x2") {
                heightText = String(sliceHeight)
                configuringSlices = true
            }
            .popover(isPresented: $configuringSlices) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("切片导出 · \(format.fileExtension.uppercased())").font(.headline)
                    HStack {
                        Text("最大高度")
                        TextField("像素", text: $heightText).frame(width: 90)
                        Text("px")
                    }
                    if model.screenshotFrame != .plain {
                        Text("切片只保留截图内容，不加外框。").font(.caption)
                    }
                    let height = Int(heightText) ?? 0
                    Button("选择保存位置…") {
                        sliceHeight = height
                        configuringSlices = false
                        run(saveSlices)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(height < 1)
                }
                .padding()
            }
            Spacer()
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable().scaledToFit()
                    .frame(width: 32, height: 34)
                    .onDrag(makeDragProvider)
                    .help("拖出 PNG")
                    .accessibilityLabel("拖出 PNG")
            }
        }
        .disabled(working || !model.canEdit || model.seamMode != .browsing)
        .padding(8)
        .overlay(alignment: .top) {
            if let feedback {
                Text(feedback).font(.callout).padding(8).background(.regularMaterial, in: .capsule)
                    .offset(y: -38).allowsHitTesting(false)
            }
        }
        .task(id: feedback) {
            guard feedback != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { feedback = nil }
        }
        .task(id: PreviewRequest(plan: model.plan, revision: model.editRevision, browsing: model.seamMode == .browsing)) {
            guard model.seamMode == .browsing else { return }
            thumbnail = nil
            guard let plan = model.plan, let renderer = model.previewRenderer else { return }
            let tile = StitchPreviewTile.make(from: plan, top: 0, pixelWidth: min(144, Int(plan.canvasSize.width)))
            let image = try? await renderer.render(tile, redactions: model.visibleRedactions,
                                                   statusBar: model.visibleStatusBar, plan: plan)
            if !Task.isCancelled { thumbnail = image }
        }
    }

    private struct PreviewRequest: Equatable {
        let plan: StitchPlan?
        let revision: Int
        let browsing: Bool
    }

    private func run(_ operation: @escaping () async throws -> Void) {
        guard !working else { return }
        feedback = nil
        working = true
        Task {
            defer { working = false }
            do { try await operation() }
            catch { model.notice = "无法交付长图。请检查目标文件夹权限和剩余空间，再试一次。" }
        }
    }

    private func copy() async throws {
        guard let files = await model.prepareShare(format: .png), let first = files.first else { return }
        defer { model.removeExportFiles(files) }
        try PasteboardService.copyPNG(try await Self.read(first))
        feedback = "已拷贝 PNG"
    }

    private func save() async throws {
        let panel = NSSavePanel()
        let selected = format
        panel.allowedContentTypes = [selected.utType]
        panel.nameFieldStringValue = "\(imageName).\(selected.fileExtension)"
        guard await panel.begin() == .OK, let destination = panel.url,
              let files = await model.prepareShare(format: selected), let first = files.first else { return }
        defer { model.removeExportFiles(files) }
        try await Self.store(first, at: destination)
        feedback = "已保存整图"
        onSaved()
    }

    private func saveSlices() async throws {
        guard sliceHeight > 0 else {
            model.notice = "切片高度至少为 1 px。"
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出到此处"
        let selected = format
        let height = sliceHeight
        guard await panel.begin() == .OK, let destination = panel.url,
              let files = await model.prepareShare(format: selected, sliceHeight: height) else { return }
        defer { model.removeExportFiles(files) }
        try await Self.storeSlices(files, in: destination)
        feedback = "已导出 \(files.count) 张切片"
        onSaved()
    }

    private func makeDragProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        let name = imageName
        provider.suggestedName = name
        let request = PreviewRequest(plan: model.plan, revision: model.editRevision, browsing: model.seamMode == .browsing)
        let workspace = try? StitchWorkspace()
        provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [],
                                            visibility: .all) { completion in
            let task = Task { @MainActor in
                guard let workspace, !Task.isCancelled,
                      request == PreviewRequest(plan: model.plan, revision: model.editRevision, browsing: model.seamMode == .browsing),
                      let files = await model.prepareShare(format: .png), let source = files.first else {
                    completion(nil, false, CocoaError(.fileWriteUnknown))
                    return
                }
                defer { model.removeExportFiles(files) }
                do {
                    let destination = workspace.url.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                        .appending(path: "\(name).png")
                    try await Self.stage(source, at: destination)
                    completion(destination, false, nil)
                } catch {
                    completion(nil, false, error)
                }
            }
            let progress = Progress(totalUnitCount: 1)
            progress.cancellationHandler = { task.cancel() }
            return progress
        }
        return provider
    }

    @concurrent
    private static func read(_ url: URL) async throws -> Data { try Data(contentsOf: url) }

    @concurrent
    private static func stage(_ source: URL, at destination: URL) async throws {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: source, to: destination)
    }

    @concurrent
    private static func store(_ source: URL, at destination: URL) async throws {
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        try Data(contentsOf: source, options: .mappedIfSafe).write(to: destination, options: .atomic)
    }

    @concurrent
    private static func storeSlices(_ sources: [URL], in destination: URL) async throws {
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        let folder = destination.appending(path: "长图切片-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            for source in sources {
                try Task.checkCancellation()
                try FileManager.default.copyItem(at: source, to: folder.appending(path: source.lastPathComponent))
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}
