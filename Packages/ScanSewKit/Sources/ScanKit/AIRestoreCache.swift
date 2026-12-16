import CryptoKit
import Foundation
import SharedKit

public struct AIRestoreCacheKey: Codable, Equatable, Hashable, Sendable {
    public let pageHash: String
    public let providerID: UUID
    public let modelID: String
    public let edition: String?

    public init(pageHash: String, providerID: UUID, modelID: String, edition: String? = nil) {
        self.pageHash = pageHash
        self.providerID = providerID
        self.modelID = modelID
        self.edition = edition
    }

    fileprivate var filename: String {
        let identity = "\(pageHash):\(providerID.uuidString):\(modelID)" + (edition.map { ":\($0)" } ?? "")
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }
}

public actor AIRestoreCache {
    public struct Draft: Codable, Sendable {
        public struct Edit: Codable, Sendable {
            public let key: AIRestoreCacheKey
            public let page: AIRestoredPage

            public init(key: AIRestoreCacheKey, page: AIRestoredPage) {
                self.key = key
                self.page = page
            }
        }

        public let providerID: UUID
        public let modelID: String
        public var edits: [UUID: Edit] = [:]

        public init(providerID: UUID, modelID: String) {
            self.providerID = providerID
            self.modelID = modelID
        }
    }

    private struct Entry: Codable {
        let version: Int
        let key: AIRestoreCacheKey
        let savedAt: Date
        let page: AIRestoredPage
    }

    private let root: URL
    public private(set) var generation = UUID()

    public init(root: URL) { self.root = root }

    public func page(for key: AIRestoreCacheKey) -> AIRestoredPage? {
        let url = root.appending(path: key.filename)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.version == 1, entry.key == key else { return nil }
        return try? entry.page.validated()
    }

    public func save(_ page: AIRestoredPage, for key: AIRestoreCacheKey, generation: UUID) throws {
        try write(Entry(version: 1, key: key, savedAt: .now, page: page.validated()), to: key.filename, generation: generation)
    }

    private struct DocumentDrafts: Codable {
        var current: Int
        var profiles: [Draft]
    }

    public func draft(documentID: UUID, providerID: UUID? = nil, modelID: String? = nil) -> Draft? {
        guard let drafts = documentDrafts(documentID) else { return nil }
        if let providerID, let modelID {
            return drafts.profiles.first { $0.providerID == providerID && $0.modelID == modelID }
        }
        return drafts.profiles.indices.contains(drafts.current) ? drafts.profiles[drafts.current] : nil
    }

    public func save(_ draft: Draft, documentID: UUID, generation: UUID) throws {
        for edit in draft.edits.values { _ = try edit.page.validated() }
        var drafts = documentDrafts(documentID) ?? DocumentDrafts(current: 0, profiles: [])
        if let index = drafts.profiles.firstIndex(where: { $0.providerID == draft.providerID && $0.modelID == draft.modelID }) {
            drafts.profiles[index] = draft
            drafts.current = index
        } else {
            drafts.profiles.append(draft)
            drafts.current = drafts.profiles.count - 1
        }
        try write(drafts, to: "draft-\(documentID).json", generation: generation)
    }

    private func documentDrafts(_ documentID: UUID) -> DocumentDrafts? {
        let url = root.appending(path: "draft-\(documentID).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DocumentDrafts.self, from: data)
    }

    public func usage() throws -> (pages: Int, bytes: Int) {
        guard FileManager.default.fileExists(atPath: root.path) else { return (0, 0) }
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey],
                                                                options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == "json" }
        return (files.count(where: { !$0.lastPathComponent.hasPrefix("draft-") }),
                try files.reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) })
    }

    public func clear() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        generation = UUID()
    }

    private func write(_ value: some Encodable, to name: String, generation: UUID) throws {
        try Task.checkCancellation()
        guard generation == self.generation else { throw CancellationError() }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(value)
        #if os(iOS)
        try data.write(to: root.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: root.appending(path: name), options: .atomic)
        #endif
    }
}

public enum AIRestorePipeline {
    @concurrent
    public static func pageHash(_ url: URL) async throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 256 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Build 17: one page → sanitized HTML. Covers and textless pages stay local as artwork.
    @concurrent
    public static func restoreHTML(url: URL, savedOCR: RecognizedText?, client: VisionAPIClient,
                                   provider: VisionProvider, modelID: String, key: String) async throws -> AIRestoredPage {
        try Task.checkCancellation()
        let (encoded, page, canvas) = try autoreleasepool {
            let image = try ImageFile.load(url)
            let page = try ReplicaPage.recognize(image, saved: savedOCR)
            let canvas = ReplicaPDFExporter.canvas(for: image)
            let frames = ReplicaPDFExporter.placements(for: page, canvas: canvas)
            guard !page.lines.isEmpty, !ReplicaPDFExporter.isFullBleedArtwork(image, page: page, frames: frames) else {
                return (nil as Data?, page, canvas)
            }
            let thumbnail = try ImageFile.loadThumbnail(url, maxPixelSize: 1440)
            return (try VisionAPIClient.encode(thumbnail, type: .jpeg, quality: 0.75), page, canvas)
        }
        guard let encoded else { return .artwork(replica: page) }
        try Task.checkCancellation()
        let reply = try await client.complete(provider: provider, model: modelID, key: key,
                                              instruction: AIHTMLPage.instruction,
                                              prompt: AIHTMLPage.prompt(ocr: page.lines.map(\.original).joined(separator: "\n"),
                                                                        canvas: canvas),
                                              image: encoded)
        return AIRestoredPage(html: try AIHTMLPage.parse(reply))
    }

    @concurrent
    public static func restore(url: URL, savedOCR: RecognizedText?, client: VisionAPIClient,
                               provider: VisionProvider, modelID: String, key: String) async throws -> AIRestoredPage {
        try Task.checkCancellation()
        let (encoded, page) = try autoreleasepool {
            let image = try ImageFile.load(url)
            let page = try ReplicaPage.recognize(image, saved: savedOCR)
            let frames = ReplicaPDFExporter.placements(for: page, canvas: ReplicaPDFExporter.canvas(for: image))
            guard !page.lines.isEmpty, !ReplicaPDFExporter.isFullBleedArtwork(image, page: page, frames: frames) else {
                return (nil as Data?, page)
            }
            let thumbnail = try ImageFile.loadThumbnail(url, maxPixelSize: 1440)
            return (try VisionAPIClient.encode(thumbnail, type: .jpeg, quality: 0.75), page)
        }
        guard let encoded else { return AIRestoredPage(replica: page) }
        try Task.checkCancellation()
        let reply = try await client.complete(provider: provider, model: modelID, key: key,
                                              instruction: ReplicaPage.instruction,
                                              prompt: page.modelPrompt(), image: encoded)
        return AIRestoredPage(replica: try page.correcting(with: reply))
    }
}
