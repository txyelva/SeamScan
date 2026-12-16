import Foundation
import StitchKit
import UniformTypeIdentifiers

public nonisolated enum LocalVideoImport {
    public static func accepts(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
    }

    @concurrent
    public static func convert(
        _ url: URL, options: StitchOptions, directory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> IncrementalStitchResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let result: IncrementalStitchResult
        do {
            result = try await VideoFrameReader().stitch(from: url, in: directory, options: options, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw StitchVideoImportError.conversionFailed
        }
        guard result.keyframeURLs.count > 1 else { throw StitchVideoImportError.noScroll }
        return result
    }
}

public nonisolated enum StitchVideoImportError: LocalizedError {
    case unavailable
    case noScroll
    case conversionFailed

    public var errorDescription: String? {
        switch self {
        case .unavailable: "无法读取录屏。请确认视频已下载到本机，再重新选择。"
        case .noScroll: "这段录屏没有可拼接的滚动内容。请选择包含连续向下滚动的录屏。"
        case .conversionFailed: "无法转换这段录屏。请重新选择一段连续滚动的视频。"
        }
    }
}
