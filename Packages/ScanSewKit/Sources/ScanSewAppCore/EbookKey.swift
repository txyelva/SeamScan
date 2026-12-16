import Foundation
import LibraryKit

public nonisolated struct EbookKey: Equatable, Sendable {
    public let documentID: UUID
    public let title: String
    public var isEmpty: Bool { pages.isEmpty }
    private let pages: [Page]

    private struct Page: Equatable {
        let id: UUID
        let original: String
        let processed: String?
        let filter: String
        let fileVersion: Date?
        let fileID: UInt64?
        let fileSize: UInt64?
    }

    @MainActor public init(document: ScanDocument, library: LibraryStore) {
        documentID = document.id
        title = document.title
        pages = document.orderedPages.map { page in
            let url = library.url(forRelativePath: page.processedImagePath ?? page.originalImagePath)
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            return Page(id: page.id, original: page.originalImagePath, processed: page.processedImagePath,
                        filter: page.filterRawValue, fileVersion: attributes?[.modificationDate] as? Date,
                        fileID: (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value,
                        fileSize: (attributes?[.size] as? NSNumber)?.uint64Value)
        }
    }
}
