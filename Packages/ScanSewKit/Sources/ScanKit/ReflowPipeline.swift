import CoreGraphics
import Foundation
import SharedKit

/// The input is an upright page. Return line boxes in normalized, bottom-left coordinates.
public protocol ReflowPageRecognizing: Sendable {
    func recognize(_ image: CGImage) async throws -> [RecognizedText.Line]
}

public struct VisionReflowPageRecognizer: ReflowPageRecognizing {
    public init() {}

    @concurrent
    public func recognize(_ image: CGImage) async throws -> [RecognizedText.Line] {
        try Task.checkCancellation()
        return try ReflowOCR.recognize(image)
    }
}

/// The editable text after layout analysis. Paragraph order and count are part of the layout.
public struct ReflowText: Sendable, Equatable {
    public var header: String?
    public var title: String?
    public var paragraphs: [String]
}

public protocol ReflowProofreading: Sendable {
    /// Keep existing header/title roles and replace text in place, preserving paragraph order.
    func proofread(_ text: ReflowText) async throws -> ReflowText
}

public struct PassthroughReflowProofreader: ReflowProofreading {
    public init() {}
    public func proofread(_ text: ReflowText) async throws -> ReflowText { text }
}

public enum ReflowProgress: Sendable, Equatable {
    case reading(completed: Int, total: Int)
    case writingPDF
}

public struct ReflowOutput: Sendable {
    public let layouts: [ReflowLayout]
    public let pdfPageRanges: [ClosedRange<Int>]

    public var plainText: String {
        layouts.map(\.plainText).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public var markdown: String { layouts.map(\.markdown).joined(separator: "\n\n---\n\n") }
}

/// Reusable offline analysis. Source files must stay available and unchanged until rendering completes.
public struct ReflowBook: Sendable {
    public let layouts: [ReflowLayout]
    fileprivate let sources: [URL]
    public fileprivate(set) var replicaPages: [ReplicaPage]? = nil

    public func applyingReplicaCorrections(_ drafts: [AIRestoredPage?]) throws -> Self {
        guard let replicaPages, drafts.count == replicaPages.count else { throw ScanError.exportFailed }
        let pages = zip(replicaPages, drafts).map { $0.applying($1?.replica) }
        return .init(layouts: pages.map { ReflowLayout.physicalLines($0.lines.map(\.text)) },
                     sources: sources, replicaPages: pages)
    }

    public static func restored(sources: [URL], drafts: [AIRestoredPage?]) throws -> ReflowBook {
        guard sources.count == drafts.count, !sources.isEmpty else { throw ScanError.exportFailed }
        let layouts = try drafts.map { page in
            if let page { return try ReflowLayout.restored(page) }
            return ReflowLayout.imagePage(reason: "该页尚未完成 AI 还原")
        }
        return ReflowBook(layouts: layouts, sources: sources)
    }

    @concurrent
    public func write(to destination: URL, style: ReflowStyle = .standard) async throws -> ReflowOutput {
        let target = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard !sources.contains(where: { $0.standardizedFileURL.resolvingSymlinksInPath() == target }) else {
            throw ScanError.exportFailed
        }
        if let replicaPages {
            let ranges = try ReplicaPDFExporter.write(to: destination, pageCount: sources.count, appearance: style.paper) { index in
                (replicaPages[index], try ImageFile.load(sources[index]))
            }
            return ReflowOutput(layouts: layouts, pdfPageRanges: ranges)
        }
        let ranges = try ReflowPDFExporter.writeLayouts(to: destination, pageCount: sources.count, style: style) { index in
            let layout = layouts[index]
            return (layout, layout.kind == .text ? nil : try ImageFile.load(sources[index]))
        }
        return ReflowOutput(layouts: layouts, pdfPageRanges: ranges)
    }
}

public struct ReflowPipeline: Sendable {
    private let recognizer: any ReflowPageRecognizing
    private let proofreader: any ReflowProofreading

    public init(recognizer: any ReflowPageRecognizing = VisionReflowPageRecognizer(),
                proofreader: any ReflowProofreading = PassthroughReflowProofreader()) {
        self.recognizer = recognizer
        self.proofreader = proofreader
    }

    /// Keeps only layouts between passes, so image memory does not grow with the document.
    /// Sources are upright, read-only files. A failed or cancelled export leaves the destination intact.
    @concurrent
    public func export(sources: [URL], to destination: URL, style: ReflowStyle = .standard,
                       progress: @Sendable (ReflowProgress) async -> Void = { _ in }) async throws -> ReflowOutput {
        try await export(sources: sources, savedRecognition: { _ in nil }, to: destination, style: style, progress: progress)
    }

    /// Reuses page-aligned canonical OCR when the caller has already saved it.
    /// Missing and legacy results continue through the configured recognizer.
    @concurrent
    public func export(sources: [URL], savedRecognition: @Sendable (Int) -> RecognizedText?, to destination: URL, style: ReflowStyle = .standard,
                       progress: @Sendable (ReflowProgress) async -> Void = { _ in }) async throws -> ReflowOutput {
        let book = try await prepare(sources: sources, savedRecognition: savedRecognition, progress: progress)
        try Task.checkCancellation()
        await progress(.writingPDF)
        return try await book.write(to: destination, style: style)
    }

    @concurrent
    public func prepare(sources: [URL], savedRecognition: @Sendable (Int) -> RecognizedText? = { _ in nil },
                        progress: @Sendable (ReflowProgress) async -> Void = { _ in }) async throws -> ReflowBook {
        try Task.checkCancellation()
        guard !sources.isEmpty else { throw ScanError.exportFailed }
        var layouts: [ReflowLayout] = []
        await progress(.reading(completed: 0, total: sources.count))
        for (index, url) in sources.enumerated() {
            try Task.checkCancellation()
            let layout = try await analyze(url, saved: savedRecognition(index))
            layouts.append(layout)
            await progress(.reading(completed: index + 1, total: sources.count))
        }
        try Task.checkCancellation()
        return ReflowBook(layouts: layouts, sources: sources)
    }

    @concurrent
    public func prepareReplica(sources: [URL], savedRecognition: @Sendable (Int) -> RecognizedText? = { _ in nil },
                               progress: @Sendable (ReflowProgress) async -> Void = { _ in }) async throws -> ReflowBook {
        guard !sources.isEmpty else { throw ScanError.exportFailed }
        var physical: [ReplicaPage] = []
        await progress(.reading(completed: 0, total: sources.count))
        for (index, url) in sources.enumerated() {
            try Task.checkCancellation()
            let lines: [RecognizedText.Line]
            if let saved = savedRecognition(index), saved.isCanonicalBookOCR == true, !saved.lines.isEmpty {
                lines = saved.lines
            } else {
                let image = try autoreleasepool { try ImageFile.load(url) }
                lines = try await recognizer.recognize(image)
            }
            physical.append(ReplicaPage(recognition: lines))
            await progress(.reading(completed: index + 1, total: sources.count))
        }
        try Task.checkCancellation()
        let layouts = physical.map { ReflowLayout.physicalLines($0.lines.map(\.text)) }
        return ReflowBook(layouts: layouts, sources: sources, replicaPages: physical)
    }

    private func analyze(_ url: URL, saved: RecognizedText?) async throws -> ReflowLayout {
        let image = try autoreleasepool { try ImageFile.load(url) }
        let lines: [RecognizedText.Line]
        if let saved, saved.isCanonicalBookOCR == true, !saved.lines.isEmpty {
            lines = saved.lines
        } else {
            lines = try await recognizer.recognize(image)
        }
        try Task.checkCancellation()
        let layout = autoreleasepool { ReflowLayout.analyze(lines: lines, image: image) }
        guard layout.kind != .image else { return layout }
        let corrected = try await proofreader.proofread(layout.editableText)
        try Task.checkCancellation()
        return try layout.replacingText(with: corrected)
    }
}
