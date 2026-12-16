import Foundation
import Observation
import ScanKit

public enum DocumentReadingMode: String, Hashable {
    case pages = "扫描页"
    case ebook = "电子书"
    case text = "文字"

    public static let libraryModes: [Self] = [.pages, .ebook, .text]
    public static let reviewModes: [Self] = [.pages, .ebook]
}

/// Keeps the prepared review images alive while a render is using them.
public nonisolated final class EbookScratch: Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }
    deinit { try? FileManager.default.removeItem(at: folder) }
}

public nonisolated struct EbookSource: Sendable {
    public let book: ReflowBook
    public var recognizedPages: [RecognizedText] = []
    public var scratch: EbookScratch?

    public init(book: ReflowBook, recognizedPages: [RecognizedText] = [], scratch: EbookScratch? = nil) {
        self.book = book
        self.recognizedPages = recognizedPages
        self.scratch = scratch
    }
}

/// Holds the file as long as either the preview or the system share sheet uses it.
public nonisolated final class EbookArtifact: Identifiable, Sendable {
    public let id = UUID()
    public let files: ScanExportFiles
    public let recognizedPages: [RecognizedText]
    public let pageRanges: [ClosedRange<Int>]

    public var url: URL { files.urls[0] }

    public init(files: ScanExportFiles, recognizedPages: [RecognizedText] = [], pageRanges: [ClosedRange<Int>] = []) {
        self.files = files
        self.recognizedPages = recognizedPages
        self.pageRanges = pageRanges
    }

    deinit { try? FileManager.default.removeItem(at: files.folder) }
}

public enum EbookProgress: Sendable {
    case preparing(completed: Int, total: Int)
    case reflow(ReflowProgress)
}

@Observable
public final class EbookPreviewModel<Key: Equatable & Sendable> {
    public init() {}

    private struct RenderKey: Equatable {
        let source: Key
        let style: ReflowStyle
    }

    private var key: RenderKey?
    private var renderedKey: RenderKey?
    private var artifact: EbookArtifact?
    private var prepared: EbookSource?
    private var generation: UUID?
    public private(set) var task: Task<Void, Never>?
    public private(set) var progress: EbookProgress?
    public private(set) var failed = false
    public private(set) var cancelled = false

    public func result(for key: Key, style: ReflowStyle = .standard) -> EbookArtifact? {
        renderedKey == RenderKey(source: key, style: style) ? artifact : nil
    }

    public func displayResult(for key: Key) -> EbookArtifact? {
        renderedKey?.source == key ? artifact : nil
    }

    public func updateKey(_ source: Key, style: ReflowStyle = .standard) {
        let key = RenderKey(source: source, style: style)
        guard self.key != key else { return }
        stop()
        if self.key?.source != source {
            artifact = nil
            renderedKey = nil
            prepared = nil
        }
        failed = false
        cancelled = false
        self.key = key
    }

    public func start(
        for key: Key, style: ReflowStyle, title: String, initialProgress: EbookProgress,
        exportsDirectory: URL? = nil,
        prepare: @escaping @MainActor (@escaping @Sendable (EbookProgress) async -> Void) async throws -> EbookSource
    ) {
        start(for: key, style: style, initialProgress: initialProgress) { [weak self] report in
            let source: EbookSource
            if let cached = self?.prepared {
                source = cached
            } else {
                source = try await prepare(report)
                try Task.checkCancellation()
                self?.prepared = source
            }
            await report(.reflow(.writingPDF))
            return try await ScanExport.renderEbook(title: title, source: source, style: style,
                                                    exportsDirectory: exportsDirectory)
        }
    }

    public func start(
        for key: Key, style: ReflowStyle = .standard, initialProgress: EbookProgress,
        generate: @escaping @MainActor (@escaping @Sendable (EbookProgress) async -> Void) async throws -> EbookArtifact
    ) {
        updateKey(key, style: style)
        guard result(for: key, style: style) == nil, task == nil else { return }
        let generation = UUID()
        self.generation = generation
        progress = prepared == nil ? initialProgress : .reflow(.writingPDF)
        failed = false
        cancelled = false
        let report: @Sendable (EbookProgress) async -> Void = { [weak self] value in
            await MainActor.run { [weak self] in
                guard let self, self.generation == generation else { return }
                self.progress = value
            }
        }
        task = Task { [weak self] in
            defer {
                if let self, self.generation == generation {
                    self.task = nil
                    self.progress = nil
                    self.generation = nil
                }
            }
            do {
                try Task.checkCancellation()
                let result = try await generate(report)
                try Task.checkCancellation()
                if let self, self.generation == generation {
                    self.artifact = result
                    self.renderedKey = RenderKey(source: key, style: style)
                }
            } catch {
                if !Task.isCancelled, self?.generation == generation { self?.failed = true }
            }
        }
    }

    public func cancel() {
        stop()
        cancelled = true
    }

    public func stop() {
        task?.cancel()
        task = nil
        generation = nil
        progress = nil
    }
}
