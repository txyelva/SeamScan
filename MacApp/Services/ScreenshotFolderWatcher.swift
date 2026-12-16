import AppKit
import CaptureKit
import ScanSewAppCore
import StitchKit
import UniformTypeIdentifiers

@MainActor @Observable
final class ScreenshotFolderWatcher {
    struct Entry: Equatable, Sendable {
        let url: URL
        let created: Date
        let modified: Date
        let bytes: Int

        nonisolated init?(_ url: URL) {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .creationDateKey,
                .contentModificationDateKey, .fileSizeKey, .contentTypeKey]),
                  values.isRegularFile == true, values.contentType?.conforms(to: .image) == true,
                  let created = values.creationDate, let modified = values.contentModificationDate,
                  let bytes = values.fileSize, bytes > 0 else { return nil }
            self.url = url
            self.created = created
            self.modified = modified
            self.bytes = bytes
        }
    }

    private let bookmarkKey = "capture.screenshotFolderBookmark"
    private let enabledKey = "capture.screenshotFolderEnabled"
    private var scope: URL?
    private var generation = UUID()
    private var poll: Task<Void, Never>?
    private var baseline: Set<URL> = []
    private var previous: [URL: Entry] = [:]
    private var handled: Set<URL> = []
    private(set) var recent: [Entry] = []
    private(set) var folderName: String?
    private(set) var enabled = false
    private(set) var preparing = false
    var status: String?

    isolated deinit {
        poll?.cancel()
        scope?.stopAccessingSecurityScopedResource()
    }

    func restore() {
        enabled = UserDefaults.standard.bool(forKey: enabledKey)
        if enabled { start() }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: enabledKey)
        if value { start() } else { stop() }
    }

    func chooseFolder() async {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.prompt = "监听此文件夹"
        guard await picker.begin() == .OK, let folder = picker.url else { return }
        do {
            let data = try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(data, forKey: bookmarkKey)
            setEnabled(true)
        } catch {
            status = "无法保存文件夹权限，请重新选择。"
        }
    }

    private func start() {
        stop()
        status = nil
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else { return }
        do {
            var stale = false
            let folder = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                                 relativeTo: nil, bookmarkDataIsStale: &stale)
            guard folder.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
            scope = folder
            if stale {
                let data = try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(data, forKey: bookmarkKey)
            }
            folderName = folder.lastPathComponent
            poll = Task { [weak self] in
                do {
                    let initial = try await Self.read(folder)
                    guard !Task.isCancelled else { return }
                    self?.baseline = Set(initial.map(\.url))
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(2))
                        let entries = try await Self.read(folder)
                        guard let self, !Task.isCancelled else { return }
                        self.update(entries)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.status = "无法读取监听文件夹，请重新选择。"
                    self?.stop()
                }
            }
        } catch {
            stop()
            status = "无法访问监听文件夹，请重新选择。"
        }
    }

    private func stop() {
        generation = UUID()
        poll?.cancel()
        poll = nil
        scope?.stopAccessingSecurityScopedResource()
        scope = nil
        recent = []
        previous = [:]
        baseline = []
        handled = []
        folderName = nil
    }

    private func update(_ entries: [Entry]) {
        let current = Dictionary(uniqueKeysWithValues: entries.map { ($0.url, $0) })
        baseline.formIntersection(current.keys)
        handled.formIntersection(current.keys)
        let candidates = entries.filter { !baseline.contains($0.url) && !handled.contains($0.url) && previous[$0.url] == $0 }
        let sorted = candidates.sorted { $0.url.path < $1.url.path }
        recent = RecentScreenshotBatch.indices(dates: sorted.map(\.created), now: .now).map { sorted[$0] }
        previous = current
    }

    func prepare() async throws -> (StitchRecentPreview, [Entry])? {
        guard let scope, !preparing, recent.count >= 2 else { return nil }
        guard scope.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { scope.stopAccessingSecurityScopedResource() }
        let entries = recent
        let generation = generation
        preparing = true
        status = nil
        defer { preparing = false }
        let workspace = try StitchWorkspace()
        let images = await Self.copy(entries, into: workspace.url)
        guard self.generation == generation, !Task.isCancelled else { return nil }
        let options = StitchOptions()
        guard let preview = try await StitchRecentPreview.prepare(images: images, workspace: workspace,
                                                                  pipeline: StitchPipeline(), options: options) else {
            guard self.generation == generation, !Task.isCancelled else { return nil }
            status = "最近的截图没有找到可拼接的重叠区域。"
            return nil
        }
        let kept = Set(preview.images.map(\.fileURL))
        let used = zip(entries, images).compactMap { entry, image in
            image.map { kept.contains($0.fileURL) } == true ? entry : nil
        }
        guard self.generation == generation, !Task.isCancelled else { return nil }
        handled.formUnion(used.map(\.url))
        recent = []
        return (preview, used)
    }

    nonisolated private static func currentEntry(_ url: URL) -> Entry? {
        Entry(URL(fileURLWithPath: url.path))
    }

    func trash(_ entries: [Entry]) throws {
        guard let scope, entries.allSatisfy({ $0.url.deletingLastPathComponent().standardizedFileURL == scope.standardizedFileURL }),
              entries.allSatisfy({ Self.currentEntry($0.url) == $0 }) else { throw CocoaError(.fileWriteNoPermission) }
        for entry in entries { try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil) }
    }

    @concurrent
    private static func read(_ folder: URL) async throws -> [Entry] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey,
            .creationDateKey, .contentModificationDateKey, .fileSizeKey, .contentTypeKey], options: .skipsHiddenFiles)
            .compactMap(Entry.init)
    }

    @concurrent
    private static func copy(_ entries: [Entry], into directory: URL) async -> [PickedImage?] {
        entries.enumerated().map { index, entry in
            guard currentEntry(entry.url) == entry else { return nil }
            let target = directory.appending(path: "\(index).\(entry.url.pathExtension)")
            do {
                try FileManager.default.copyItem(at: entry.url, to: target)
                return PickedImage(fileURL: target, assetIdentifier: nil)
            } catch { return nil }
        }
    }
}
