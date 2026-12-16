import LibraryKit
import Foundation
import ScanKit
import SharedKit

public enum ScanExportFormat: Sendable {
    case pdf, text, images, reflowPDF, replicaPDF
}

public nonisolated struct ScanExportPage: Sendable {
    public let id: UUID
    public let imageURL: URL
    public let text: String?
    public let layout: Data?

    public init(id: UUID = UUID(), imageURL: URL, text: String?, layout: Data?) {
        self.id = id
        self.imageURL = imageURL
        self.text = text
        self.layout = layout
    }

    public nonisolated var recognizedText: RecognizedText? {
        if let layout, let stored = try? JSONDecoder().decode(RecognizedText.self, from: layout) {
            return stored
        }
        // 只有纯文本的旧页面也能搜索。该类页面没有原始文字坐标。
        guard let text, !text.isEmpty else { return nil }
        let lines = text.split(whereSeparator: \.isNewline)
        let height = 0.9 / Double(max(lines.count, 1))
        return RecognizedText(lines: lines.enumerated().map { index, line in
            .init(text: String(line),
                  boundingBox: CGRect(x: 0.05, y: 0.95 - Double(index + 1) * height, width: 0.9, height: height),
                  confidence: 0)
        })
    }
}

public nonisolated struct ScanExportFiles: Identifiable, Sendable {
    public let id = UUID()
    public let folder: URL
    public let urls: [URL]

    public init(folder: URL, urls: [URL]) {
        self.folder = folder
        self.urls = urls
    }
}

public enum ScanExport {
    @MainActor
    public static func pages(for document: ScanDocument, in library: LibraryStore) -> [ScanExportPage] {
        document.orderedPages.map { page in
            ScanExportPage(
                id: page.id, imageURL: library.url(forRelativePath: page.processedImagePath ?? page.originalImagePath),
                text: page.recognizedText, layout: page.recognizedTextLayout
            )
        }
    }

    @concurrent
    public nonisolated static func makeFiles(
        title: String, pages: [ScanExportPage], format: ScanExportFormat, exporter: any DocumentExporting,
        reflow: ReflowPipeline = ReflowPipeline(), style: ReflowStyle = .standard, exportsDirectory: URL? = nil,
        textOverride: [String?]? = nil,
        progress: @Sendable (ReflowProgress) async -> Void = { _ in }
    ) async throws -> ScanExportFiles {
        guard !pages.isEmpty else { throw ScanError.exportFailed }

        let folder = try makeExportFolder(exportsDirectory)
        let name = safeName(title)
        do {
            let urls: [URL]
            switch format {
            case .pdf:
                let url = folder.appending(path: "\(name).pdf")
                try exporter.exportPDF(pageCount: pages.count, pageSize: .fitImage, includeTextLayer: true, to: url) { index in
                    let page = pages[index]
                    return ExportPage(image: try ImageFile.load(page.imageURL), text: page.recognizedText)
                }
                urls = [url]
            case .reflowPDF:
                let url = folder.appending(path: "\(name)-重排电子书.pdf")
                _ = try await reflow.export(sources: pages.map(\.imageURL),
                                            savedRecognition: { pages[$0].recognizedText },
                                            to: url, style: style, progress: progress)
                try Task.checkCancellation()
                urls = [url]
            case .replicaPDF:
                let url = folder.appending(path: "\(name)-原版复刻.pdf")
                let book = try await reflow.prepareReplica(sources: pages.map(\.imageURL),
                                                           savedRecognition: { pages[$0].recognizedText }, progress: progress)
                await progress(.writingPDF)
                _ = try await book.write(to: url, style: style)
                urls = [url]
            case .text:
                let url = folder.appending(path: "\(name).txt")
                try exporter.exportText(pageTexts: textOverride ?? pages.map(\.text), to: url)
                urls = [url]
            case .images:
                urls = try pages.enumerated().map { index, page in
                    try Task.checkCancellation()
                    let url = folder.appending(path: "\(name)-\(index + 1).jpg")
                    try FileManager.default.copyItem(at: page.imageURL, to: url)
                    return url
                }
            }
            try Task.checkCancellation()
            return ScanExportFiles(folder: folder, urls: urls)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    @concurrent
    public nonisolated static func renderEbook(
        title: String, source: EbookSource, style: ReflowStyle, exportsDirectory: URL? = nil,
        textOverride: [String?]? = nil, isAI: Bool = false
    ) async throws -> EbookArtifact {
        #if DEBUG
        let folder = try makeExportFolder(exportsDirectory ?? AIRestoreDiagnostics.root?.appending(path: "exports"))
        #else
        let folder = try makeExportFolder(exportsDirectory)
        #endif
        let edition = isAI ? "AI还原版" : (source.book.replicaPages == nil ? "重排电子书" : "原版复刻")
        let url = folder.appending(path: "\(safeName(title))-\(edition).pdf")
        do {
            #if DEBUG
            let started = ContinuousClock.now
            #endif
            let output = try await source.book.write(to: url, style: style)
            try Task.checkCancellation()
            #if DEBUG
            AIRestoreDiagnostics.recordPDF(url, isAI: isAI, duration: started.duration(to: .now))
            #endif
            return EbookArtifact(files: ScanExportFiles(folder: folder, urls: [url]),
                                 recognizedPages: source.recognizedPages, pageRanges: output.pdfPageRanges)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private nonisolated static func makeExportFolder(_ exportsDirectory: URL?) throws -> URL {
        let root = try exportsDirectory ?? AppGroup.url(for: .exports)
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    public nonisolated static func safeName(_ title: String) -> String {
        let safeTitle = title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return safeTitle.isEmpty || safeTitle.hasPrefix(".") ? "扫描文档" : String(safeTitle.prefix(60))
    }

    public static func saveToPhotos(_ urls: [URL], using saver: any PhotoSaving) async throws {
        try await saver.saveToPhotos(urls)
    }
}

public enum ScanExportError: Error {
    case photosPermission
}
