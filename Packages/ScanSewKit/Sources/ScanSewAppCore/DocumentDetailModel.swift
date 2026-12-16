import Foundation
import LibraryKit
import Observation
import ScanKit

@Observable
public final class DocumentDetailModel {
    public var mode: DocumentReadingMode = .pages
    public var useAI = false
    public var useAIText = false
    public var sourceIndex = 0
    public let ebook = EbookPreviewModel<EbookKey>()
    public let restoration = AIRestoration()

    public init() {}

    public func sourceURL(in pages: [ScanExportPage]) -> URL? {
        pages.indices.contains(sourceIndex) ? pages[sourceIndex].imageURL : nil
    }
}
