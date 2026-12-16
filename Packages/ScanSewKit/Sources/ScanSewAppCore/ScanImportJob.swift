import Foundation
import ImageIO
import ScanKit

/// Imported originals stay on disk until the last review page referencing the batch is released.
public nonisolated struct ScanImportJob: Sendable {
    private let imported: LocalDocumentImport

    public var pageCount: Int { imported.images.count }

    @concurrent
    public static func prepare(_ urls: [URL]) async throws -> Self {
        Self(imported: try await LocalDocumentImport.prepare(urls, allowsPDF: true))
    }

    @MainActor
    public func append(to model: ScanReviewModel, filter: ScanFilter) {
        model.appendPages(count: pageCount, defaultFilter: filter) { loadPage($0) }
    }

    public func loadPage(_ index: Int) -> ScanReviewImage? {
        guard imported.images.indices.contains(index),
              let source = CGImageSourceCreateWithURL(imported.images[index] as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let raw = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        return ScanReviewImage(image, orientation: CGImagePropertyOrientation(rawValue: raw) ?? .up)
    }
}
