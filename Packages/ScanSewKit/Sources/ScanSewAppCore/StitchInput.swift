import Foundation
import SharedKit
import StitchKit

public enum StitchInput {
    case localFiles([URL])
    case imported(LocalDocumentImport)
    case videoURL(URL)
    case prepared(StitchRecentPreview)
    case inbox(String, load: @MainActor (String) throws -> InboxJob)
    case imageLoader(@MainActor (URL) async throws -> [PickedImage])
    case videoLoader(@MainActor (StitchOptions, URL, @escaping @Sendable (Double) -> Void) async throws -> IncrementalStitchResult)
}
