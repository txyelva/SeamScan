import ScanSewAppCore
import StitchKit

extension StitchRecentPreview {
    @concurrent
    static func prepare(
        ids: [String], photos: PhotoLibraryService, pipeline: StitchPipeline, options: StitchOptions
    ) async throws -> Self? {
        let workspace = try StitchWorkspace()
        let images = try await photos.exportAvailableScreenshots(ids, to: workspace.url)
        return try await prepare(images: images, workspace: workspace, pipeline: pipeline, options: options)
    }
}
