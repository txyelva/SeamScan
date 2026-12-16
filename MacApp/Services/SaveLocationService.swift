import AppKit
import CaptureKit
import UniformTypeIdentifiers

enum SaveLocationService {
    private static let key = "capture.saveFolder"

    static var status: FolderBookmarkStatus {
        guard UserDefaults.standard.data(forKey: key) != nil else { return .notSelected }
        guard let location = try? resolve() else { return .unavailable }
        return location.stale ? .stale : .available
    }

    private static let lastFolderKey = "capture.lastSaveFolder"

    private static var openableFolder: URL? {
        if let url = UserDefaults.standard.url(forKey: lastFolderKey),
           (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return url }
        return (try? resolve())?.url
    }

    static var canOpenFolder: Bool { openableFolder != nil }

    static func openLastFolder() {
        if let folder = openableFolder { NSWorkspace.shared.open(folder) }
    }

    static var folderName: String? { (try? resolve())?.url.path(percentEncoded: false) }

    static func chooseFolder() async throws {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        guard await panel.begin() == .OK, let url = panel.url else { return }
        try remember(url)
    }

    static func clearFolder() { UserDefaults.standard.removeObject(forKey: key) }

    @discardableResult
    static func save(_ file: CaptureFile) async throws -> Bool {
        let preferences = CapturePreferences()
        let type: UTType = preferences.format == .jpg ? .jpeg : .png
        let ext = preferences.format.rawValue
        let stem = (file.filename as NSString).deletingPathExtension
        let filename = "\(stem).\(ext)"
        let quality = preferences.jpgQuality
        let data = type == .png ? file.png : try await Task.detached {
            try CaptureFile.encode(file.image, as: .jpeg, quality: quality)
        }.value
        if let location = try? resolve() {
            let url = location.url
            if url.startAccessingSecurityScopedResource() {
                defer { url.stopAccessingSecurityScopedResource() }
                if location.stale { try? remember(url) }
                if (try? await writeUnique(data, stem: stem, ext: ext, to: url)) != nil {
                    UserDefaults.standard.set(url, forKey: lastFolderKey)
                    return true
                }
            }
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = filename
        panel.canCreateDirectories = true
        NSApp.activate()
        guard await panel.begin() == .OK, let url = panel.url else { return false }
        try await Task.detached { try data.write(to: url, options: .atomic) }.value
        UserDefaults.standard.set(url.deletingLastPathComponent(), forKey: lastFolderKey)
        return true
    }

    private static func remember(_ url: URL) throws {
        let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil,
                                            relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: key)
    }

    private static func resolve() throws -> (url: URL, stale: Bool)? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        return (url, stale)
    }

    @concurrent
    private static func writeUnique(_ data: Data, stem: String, ext: String, to folder: URL) async throws {
        let temporary = folder.appendingPathComponent(".ScanSew-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary, options: .withoutOverwriting)
        for index in 1...100 {
            let suffix = index == 1 ? "" : "_\(index)"
            let filename = "\(stem)\(suffix).\(ext)"
            do {
                try FileManager.default.moveItem(at: temporary, to: folder.appendingPathComponent(filename))
                return
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
