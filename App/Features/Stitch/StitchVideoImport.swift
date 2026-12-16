import ScanSewAppCore
import CoreTransferable
import Foundation
import PhotosUI
import StitchKit
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct StitchVideoImport: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { file in
            // 系统交给 Transferable 的 URL 只在回调期间有效。
            let url = FileManager.default.temporaryDirectory
                .appending(path: UUID().uuidString)
                .appendingPathExtension(file.file.pathExtension)
            try FileManager.default.copyItem(at: file.file, to: url)
            return Self(url: url)
        }
    }

    static func convert(
        _ item: PhotosPickerItem, options: StitchOptions, directory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> IncrementalStitchResult {
        guard let video = try? await item.loadTransferable(type: StitchVideoImport.self) else {
            throw StitchVideoImportError.unavailable
        }
        defer { try? FileManager.default.removeItem(at: video.url) }
        return try await LocalVideoImport.convert(video.url, options: options, directory: directory, progress: progress)
    }
}
