import CoreGraphics
import Foundation
import SharedKit
import SwiftData

/// 文库的读写入口：负责「数据库记录」和「磁盘上的页面图片」保持一致（任务卡 M2-1）。
@MainActor
public final class LibraryStore {
    public static let schema = Schema([ScanDocument.self, ScanPage.self])

    public let container: ModelContainer
    public let rootDirectory: URL

    public var context: ModelContext { container.mainContext }

    /// - Parameter inMemory: 测试和 SwiftUI 预览用 true。
    public convenience init(inMemory: Bool = false, rootDirectory: URL? = nil) throws {
        let configuration = ModelConfiguration(schema: Self.schema, isStoredInMemoryOnly: inMemory)
        try self.init(configuration: configuration, rootDirectory: rootDirectory)
    }

    /// Use a dedicated Application Support directory for both the database and page files.
    public convenience init(applicationSupportDirectory root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let configuration = ModelConfiguration(schema: Self.schema, url: root.appending(path: "Library.store"))
        try self.init(configuration: configuration, rootDirectory: root.appending(path: "Pages", directoryHint: .isDirectory))
    }

    init(configuration: ModelConfiguration, rootDirectory: URL?) throws {
        container = try ModelContainer(for: Self.schema, configurations: [configuration])
        self.rootDirectory = try rootDirectory ?? AppGroup.url(for: .scans)
        // 内存库（测试、预览，以及磁盘数据库打不开时 App 的退路）看不到磁盘上已提交的文档：
        // 按它判断会把「中断删除、本该恢复」的文档图片当成已删除清掉。只有持久库才做恢复
        if !configuration.isStoredInMemoryOnly { recoverInterruptedDeletions() }
    }

    // MARK: 路径约定（已实现）

    public func directory(for document: ScanDocument) -> URL {
        rootDirectory.appending(path: document.id.uuidString, directoryHint: .isDirectory)
    }

    public func url(forRelativePath path: String) -> URL {
        rootDirectory.appending(path: path)
    }

    public static func originalImagePath(documentID: UUID, pageID: UUID) -> String {
        "\(documentID.uuidString)/\(pageID.uuidString)-original.jpg"
    }

    public static func processedImagePath(documentID: UUID, pageID: UUID) -> String {
        "\(documentID.uuidString)/\(pageID.uuidString)-processed.jpg"
    }

    /// 处理后的图被压平时，文字识别用的压平前的图（与不压平时的处理结果相同）。识别完成后删除
    public static func recognitionSourcePath(documentID: UUID, pageID: UUID) -> String {
        "\(documentID.uuidString)/\(pageID.uuidString)-recognition.jpg"
    }

    /// 识别结果从压平前换算到压平后用的坐标对应（`DewarpMapping` 的 JSON）。识别完成后删除
    public static func recognitionMappingPath(documentID: UUID, pageID: UUID) -> String {
        "\(documentID.uuidString)/\(pageID.uuidString)-recognition-map.json"
    }

    /// 一页处理后的结果。识别图与显示图不同时，随页保存识别图和坐标换算记录。
    /// 识别完后，文字框换算到 `image` 上，识别文件可删除。
    public struct ProcessedPage: @unchecked Sendable {
        public var image: CGImage
        public var recognitionSource: CGImage?
        public var recognitionMapping: Data?

        public init(image: CGImage, recognitionSource: CGImage? = nil, recognitionMapping: Data? = nil) {
            self.image = image
            self.recognitionSource = recognitionSource
            self.recognitionMapping = recognitionMapping
        }
    }

    /// 压平页的识别用图和坐标对应；没有（不是压平页，或者已经识别完）时返回 nil
    public func recognitionSource(documentID: UUID, pageID: UUID) -> (image: URL, mapping: Data)? {
        let image = url(forRelativePath: Self.recognitionSourcePath(documentID: documentID, pageID: pageID))
        let mapping = url(forRelativePath: Self.recognitionMappingPath(documentID: documentID, pageID: pageID))
        guard FileManager.default.fileExists(atPath: image.path), let data = try? Data(contentsOf: mapping) else { return nil }
        return (image, data)
    }

    /// 识别结果存好后删掉识别用图和坐标对应
    public func removeRecognitionSource(documentID: UUID, pageID: UUID) {
        for path in [Self.recognitionSourcePath(documentID: documentID, pageID: pageID),
                     Self.recognitionMappingPath(documentID: documentID, pageID: pageID)] {
            try? FileManager.default.removeItem(at: url(forRelativePath: path))
        }
    }

    @discardableResult
    public func createDocument(title: String = ScanDocument.defaultTitle(), pageImages: [CGImage]) async throws -> ScanDocument {
        try await createDocument(title: title, pageCount: pageImages.count) { pageImages[$0] }
    }

    /// Load and encode one page at a time before making the document visible.
    @discardableResult
    public func createDocument(
        title: String = ScanDocument.defaultTitle(),
        pageCount: Int,
        filterRawValues: [String]? = nil,
        processPage: ((Int, CGImage) async throws -> CGImage?)? = nil,
        loadPage: (Int) async throws -> CGImage
    ) async throws -> ScanDocument {
        let process: ((Int, CGImage) async throws -> ProcessedPage?)? = processPage.map { process in
            { index, original in try await process(index, original).map { ProcessedPage(image: $0) } }
        }
        return try await createDocument(title: title, pageCount: pageCount, filterRawValues: filterRawValues,
                                        processPages: process, loadPage: loadPage)
    }

    /// 同上；处理结果可以带上压平前的识别用图和坐标对应（见 `ProcessedPage`）。
    @discardableResult
    public func createDocument(
        title: String = ScanDocument.defaultTitle(),
        pageCount: Int,
        filterRawValues: [String]? = nil,
        processPages processPage: ((Int, CGImage) async throws -> ProcessedPage?)?,
        loadPage: (Int) async throws -> CGImage
    ) async throws -> ScanDocument {
        guard pageCount > 0 else { throw LibraryError.emptyDocument }
        guard filterRawValues == nil || filterRawValues?.count == pageCount else {
            throw LibraryError.invalidPageFilters
        }
        let document = ScanDocument(title: title)
        let folder = directory(for: document)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            for order in 0..<pageCount {
                try Task.checkCancellation()
                let pageID = UUID()
                let path = Self.originalImagePath(documentID: document.id, pageID: pageID)
                let image = try await loadPage(order)
                try await Self.writePage(image, to: url(forRelativePath: path))
                let page = ScanPage(id: pageID, order: order, originalImagePath: path,
                                    filterRawValue: filterRawValues?[order] ?? "original")
                if let processed = try await processPage?(order, image) {
                    let processedPath = Self.processedImagePath(documentID: document.id, pageID: pageID)
                    try await Self.writePage(processed.image, to: url(forRelativePath: processedPath))
                    page.processedImagePath = processedPath
                    if let source = processed.recognitionSource, let mapping = processed.recognitionMapping {
                        let sourcePath = Self.recognitionSourcePath(documentID: document.id, pageID: pageID)
                        try await Self.writePage(source, to: url(forRelativePath: sourcePath))
                        let mappingPath = Self.recognitionMappingPath(documentID: document.id, pageID: pageID)
                        try mapping.write(to: url(forRelativePath: mappingPath), options: .atomic)
                    }
                }
                document.pages.append(page)
            }
            try Task.checkCancellation()
            do {
                try context.transaction { context.insert(document) }
            } catch {
                context.rollback()
                throw error
            }
            return document
        } catch {
            try FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    @concurrent
    private static func writePage(_ image: CGImage, to url: URL) async throws {
        try ImageFile.write(image, to: url, format: .jpeg)
    }

    public func delete(_ document: ScanDocument) throws {
        let folder = directory(for: document)
        let staged = rootDirectory.appending(path: ".delete-\(document.id.uuidString)")
        let files = FileManager.default
        let hasImages = files.fileExists(atPath: folder.path)
        if hasImages { try files.moveItem(at: folder, to: staged) }
        do {
            try context.transaction { context.delete(document) }
        } catch {
            context.rollback()
            if hasImages { try files.moveItem(at: staged, to: folder) }
            throw error
        }
        if hasImages {
            do { try files.removeItem(at: staged) }
            catch { Log.library.error("无法清理已删除文档的图片：\(error.localizedDescription)") }
        }
    }

    private func recoverInterruptedDeletions() {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let entries = try? files.contentsOfDirectory(
            at: rootDirectory, includingPropertiesForKeys: Array(keys)
        ) else { return }

        for entry in entries where entry.lastPathComponent.hasPrefix(".delete-") {
            guard let id = UUID(uuidString: String(entry.lastPathComponent.dropFirst(".delete-".count))),
                  let values = try? entry.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink != true
            else { continue }

            do {
                if let document = try document(withID: id) {
                    let folder = directory(for: document)
                    if !files.fileExists(atPath: folder.path) {
                        try files.moveItem(at: entry, to: folder)
                    }
                } else {
                    try files.removeItem(at: entry)
                }
            } catch {
                Log.library.error("无法恢复中断的文档删除：\(error.localizedDescription)")
            }
        }
    }

    /// Save text and layout together so the page becomes searchable only after a successful write.
    public func saveRecognition(text: String, layout: Data, for page: ScanPage) throws {
        do {
            try context.transaction {
                page.recognizedText = text
                page.recognizedTextLayout = layout
            }
        } catch {
            context.rollback()
            throw error
        }
    }

    public func document(withID id: UUID) throws -> ScanDocument? {
        var query = FetchDescriptor<ScanDocument>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    public func search(_ query: String) throws -> [ScanDocument] {
        let documents = try context.fetch(FetchDescriptor<ScanDocument>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))
        return Self.matching(documents, query: query)
    }

    public static func matching(_ documents: [ScanDocument], query: String) -> [ScanDocument] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return documents }
        return documents.filter {
            $0.title.localizedStandardContains(term) || $0.fullText.localizedStandardContains(term)
        }
    }
}

public enum LibraryError: Error, Equatable {
    case emptyDocument
    case invalidPageFilters
}
