import Foundation

@MainActor
public protocol PhotoSaving {
    func saveToPhotos(fileURL: URL) async throws
    func saveToPhotos(_ urls: [URL]) async throws
    func deleteAssets(identifiers: [String]) async throws -> Bool
}

public extension PhotoSaving {
    func saveToPhotos(_ urls: [URL]) async throws {
        for url in urls { try await saveToPhotos(fileURL: url) }
    }
}

public nonisolated struct PickedImage: Sendable, Hashable {
    public let fileURL: URL
    public let assetIdentifier: String?

    public init(fileURL: URL, assetIdentifier: String?) {
        self.fileURL = fileURL
        self.assetIdentifier = assetIdentifier
    }
}

public nonisolated enum AppError: LocalizedError {
    case photoImportFailed
    case photoReadDenied
    case notEnoughScreenshots
    case photoAddDenied
    case photoDeleteDenied
    case invalidSliceHeight

    public var errorDescription: String? {
        switch self {
        case .photoReadDenied: "请在系统设置中允许此 App 读取相册，或回到 App 手动选择截图。"
        case .notEnoughScreenshots: "相册中可读取的截图不足两张。截取同一页面的连续画面后再试。"
        case .photoImportFailed: "无法读取截图。请确认截图已下载到本机，再重新选择。"
        case .photoAddDenied: "无法添加照片。请在系统设置中允许此 App 添加照片，再试一次。"
        case .photoDeleteDenied: "无法访问全部原图。可在系统设置中授权，或到相册手动删除。"
        case .invalidSliceHeight: "请先在设置中选择有效的切片高度。"
        }
    }
}
