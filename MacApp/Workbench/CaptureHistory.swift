import AppKit
import Observation
import ScanSewAppCore
import SharedKit
import SwiftUI

@Observable
final class CaptureHistory {
    struct Entry: Identifiable {
        let id: UUID
        let workspace: StitchWorkspace
        let url: URL
        let filename: String
        let thumbnail: CGImage

        @concurrent
        func load() async throws -> CaptureFile {
            try CaptureFile(image: ImageFile.load(url), png: Data(contentsOf: url), filename: filename)
        }
    }

    private(set) var entries: [Entry] = []

    func remove(_ ids: Set<UUID>) {
        entries.removeAll { ids.contains($0.id) }
    }

    func record(_ file: CaptureFile) async {
        guard let workspace = try? StitchWorkspace() else { return }
        let id = UUID()
        let url = workspace.url.appending(path: id.uuidString + ".png")
        do {
            let thumbnail = try await Self.stage(file.png, at: url)
            entries.insert(Entry(id: id, workspace: workspace, url: url, filename: file.filename, thumbnail: thumbnail), at: 0)
            if entries.count > 20 {
                entries.removeLast()
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
        }
    }

    @concurrent
    private static func stage(_ png: Data, at url: URL) async throws -> CGImage {
        try png.write(to: url, options: .atomic)
        return try ImageFile.loadThumbnail(url, maxPixelSize: 180)
    }
}

struct CaptureHistoryView: View {
    let capture: CaptureCoordinator
    let stitch: ([CaptureHistory.Entry]) -> Void
    @State private var selection: Set<UUID> = []
    @State private var error = false

    var body: some View {
        if capture.history.entries.isEmpty {
            ContentUnavailableView("暂无截图", systemImage: "clock",
                                   description: Text("本次打开 App 后截取的图片会出现在这里。"))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Button(selection.count == 1 ? "编辑与加框" : "拼接所选截图", systemImage: "rectangle.stack") {
                        stitch(capture.history.entries.reversed().filter { selection.contains($0.id) })
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.isEmpty)
                    Spacer()
                    Text("最近 \(capture.history.entries.count) 张 · 无框").foregroundStyle(.secondary)
                    Button("移出历史", systemImage: "minus.circle") {
                        capture.history.remove(selection)
                        selection.removeAll()
                    }
                    .disabled(selection.isEmpty)
                    .help("仅移除历史记录，保留已保存的文件")
                }
                .padding(12)
                List(capture.history.entries, selection: $selection) { entry in
                    HStack {
                        Button { deliver(.pin, entry) } label: {
                            Image(decorative: entry.thumbnail, scale: 1)
                                .resizable().scaledToFit().frame(width: 68, height: 54)
                        }
                        .help("重新贴图")
                        .accessibilityLabel("重新贴图")
                        Text(entry.filename).lineLimit(1).truncationMode(.middle).help(entry.filename)
                        Spacer()
                        Button("加框", systemImage: "rectangle.inset.filled") { stitch([entry]) }
                        Button("标注", systemImage: "pencil.tip") { deliver(.markup, entry) }
                        Button("拷贝", systemImage: "document.on.document") { deliver(.copy, entry) }
                        Button("存储", systemImage: "square.and.arrow.down") { deliver(.save, entry) }
                    }
                    .buttonStyle(.borderless)
                    .tag(entry.id)
                }
            }
            .onChange(of: capture.history.entries.map(\.id)) { _, ids in selection.formIntersection(ids) }
            .alert("无法读取这张截图", isPresented: $error) { Button("好", role: .cancel) {} }
        }
    }

    private func deliver(_ action: CaptureDelivery, _ entry: CaptureHistory.Entry) {
        Task {
            do { await capture.performFromPanel(action, file: try await entry.load()) }
            catch { self.error = true }
        }
    }
}
