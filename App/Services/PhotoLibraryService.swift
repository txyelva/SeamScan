import ScanSewAppCore
import Foundation
import Photos
import PhotosUI
import SharedKit
import SwiftUI

@MainActor
protocol StitchPhotoLibrary: PhotoSaving {
    func exportPickedItems(_ items: [PhotosPickerItem], to directory: URL) async throws -> [PickedImage]
    func exportScreenshots(_ ids: [String], to directory: URL) async throws -> [PickedImage]
}

/// 系统相册相关操作。
@MainActor
final class PhotoLibraryService: StitchPhotoLibrary {
    func exportPickedItems(_ items: [PhotosPickerItem], to directory: URL) async throws -> [PickedImage] {
        let identifiers = items.compactMap(\.itemIdentifier)
        var dates: [String: Date] = [:]
        if items.count > 1, !identifiers.isEmpty {
            var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if access == .notDetermined {
                access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            }
            if access == .authorized || access == .limited {
                let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
                for index in 0..<assets.count {
                    let asset = assets.object(at: index)
                    dates[asset.localIdentifier] = asset.creationDate
                }
            }
        }

        let order = PhotoImport.captureOrder(items.map { $0.itemIdentifier.flatMap { dates[$0] } })
        return try await PhotoImport.map(order.map { items[$0] }) { index, item in
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw AppError.photoImportFailed
            }
            let url = directory.appending(path: "\(index).image")
            try await Self.write(data, to: url)
            return PickedImage(fileURL: url, assetIdentifier: item.itemIdentifier)
        }
    }

    @concurrent
    private static func write(_ data: Data, to url: URL) async throws {
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }

    func saveToPhotos(_ urls: [URL]) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw ScanExportError.photosPermission }
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            for url in urls {
                let creation = PHAssetCreationRequest.forAsset()
                creation.addResource(with: .photo, fileURL: url, options: nil)
            }
        }
    }

    func saveToPhotos(fileURL: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw AppError.photoAddDenied
        }
        // PhotoKit 在自己的变更队列运行此闭包。
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: fileURL, options: nil)
        }
    }

    /// 返回 false 表示用户取消了系统删除确认。
    func deleteAssets(identifiers: [String]) async throws -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw AppError.photoDeleteDenied
        }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        guard assets.count == Set(identifiers).count else { throw AppError.photoDeleteDenied }
        do {
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                PHAssetChangeRequest.deleteAssets(assets)
            }
            return true
        } catch let error as PHPhotosError where error.code == .userCancelled {
            return false
        }
    }

    func recentScreenshotIDs(limit: Int) async throws -> [String] {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { throw AppError.photoReadDenied }
        let assets = await Self.screenshots(limit: limit)
        guard assets.count >= 2 else { throw AppError.notEnoughScreenshots }
        return assets.reversed().map(\.localIdentifier)
    }

    func exportScreenshots(_ ids: [String], to directory: URL) async throws -> [PickedImage] {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { throw AppError.photoReadDenied }
        let assets = Self.screenshotAssets(ids)
        var images: [PickedImage] = []
        for (index, id) in ids.enumerated() {
            images.append(try await Self.exportScreenshot(assets[id], id: id, index: index, to: directory))
        }
        return images
    }

    var canOpenRecentStitchAutomatically: Bool {
        PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
    }

    /// Leave a gap for a missing or cloud-only screenshot so its neighbors are never treated as adjacent.
    func exportAvailableScreenshots(_ ids: [String], to directory: URL) async throws -> [PickedImage?] {
        guard canOpenRecentStitchAutomatically else { throw AppError.photoReadDenied }
        let assets = Self.screenshotAssets(ids)
        var images: [PickedImage?] = []
        for (index, id) in ids.enumerated() {
            let image = try? await Self.exportScreenshot(assets[id], id: id, index: index, to: directory)
            try Task.checkCancellation()
            images.append(image)
        }
        return images
    }

    private static func screenshotAssets(_ ids: [String]) -> [String: PHAsset] {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        return Dictionary(uniqueKeysWithValues: (0..<assets.count).map {
            let asset = assets.object(at: $0)
            return (asset.localIdentifier, asset)
        })
    }

    private static func exportScreenshot(_ asset: PHAsset?, id: String, index: Int, to directory: URL) async throws -> PickedImage {
        try Task.checkCancellation()
        guard let asset, asset.mediaSubtypes.contains(.photoScreenshot),
              let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo })
        else { throw AppError.photoImportFailed }
        let url = directory.appending(path: "screenshot-\(index).image")
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
        return PickedImage(fileURL: url, assetIdentifier: id)
    }

    @concurrent
    private static func screenshots(limit: Int, since date: Date? = nil) async -> [PHAsset] {
        let options = PHFetchOptions()
        let subtype = NSPredicate(format: "(mediaSubtype & %d) != 0", Int(PHAssetMediaSubtype.photoScreenshot.rawValue))
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let limit = min(max(limit, 2), 300)
        if let date {
            options.predicate = NSPredicate(format: "creationDate >= %@", date as NSDate)
            let assets = PHAsset.fetchAssets(with: .image, options: options)
            return Array((0..<assets.count).lazy.map { assets.object(at: $0) }
                         .filter { $0.mediaSubtypes.contains(.photoScreenshot) }.prefix(limit))
        }
        options.predicate = subtype
        options.fetchLimit = limit
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        return (0..<assets.count).map { assets.object(at: $0) }
    }

    /// 最近一段时间内连续截的一组图，用于在长图首页提示（M5-3）。
    func recentScreenshotBurst(within interval: TimeInterval = 600) async -> [String] {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited, interval.isFinite, interval > 0 else { return [] }
        let assets = await Self.screenshots(limit: 300, since: Date().addingTimeInterval(-interval))
        return assets.reversed().map(\.localIdentifier)
    }

    func screenshotChanges() -> AsyncStream<Void> {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            guard status == .authorized || status == .limited else {
                continuation.finish()
                return
            }
            let observer = ScreenshotChangeObserver(continuation)
            PHPhotoLibrary.shared().register(observer)
            continuation.onTermination = { _ in
                PHPhotoLibrary.shared().unregisterChangeObserver(observer)
            }
        }
    }
}

nonisolated private final class ScreenshotChangeObserver: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    private let continuation: AsyncStream<Void>.Continuation

    init(_ continuation: AsyncStream<Void>.Continuation) {
        self.continuation = continuation
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        continuation.yield(())
    }
}

nonisolated enum PhotoImport {
    static func newScreenshotGroup(_ ids: [String], after lastHandled: String) -> [String] {
        let start = ids.lastIndex(of: lastHandled).map { $0 + 1 } ?? ids.startIndex
        let newer = ids[start...]
        return newer.count >= 2 ? Array(newer) : []
    }

    static func newScreenshotGroup(_ ids: [String], after lastHandled: String, handledGroup: String) -> [String] {
        let previouslyHandled = Set(handledGroup.split(separator: "\n").map(String.init))
        let latest = ids.last(where: { $0 == lastHandled || previouslyHandled.contains($0) }) ?? lastHandled
        return newScreenshotGroup(ids, after: latest)
    }

    static func recordingScreenshotGroup(_ ids: [String], after previous: String) -> String {
        let newIDs = Set(ids)
        let retained = previous.split(separator: "\n").map(String.init).filter { !newIDs.contains($0) }
        return (retained + ids).suffix(300).joined(separator: "\n")
    }

    static func captureOrder(_ dates: [Date?]) -> [Int] {
        let known = dates.compactMap { $0 }
        guard known.count == dates.count else {
            return Array(dates.indices)
        }
        return known.indices.sorted { first, second in
            known[first] == known[second] ? first < second : known[first] < known[second]
        }
    }

    static func map<Input: Sendable, Output: Sendable>(
        _ items: [Input], operation: @escaping @Sendable (Int, Input) async throws -> Output
    ) async throws -> [Output] {
        try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            var next = 0
            var results = [Output?](repeating: nil, count: items.count)
            while next < min(4, items.count) {
                let index = next
                group.addTask { (index, try await operation(index, items[index])) }
                next += 1
            }
            while let (index, result) = try await group.next() {
                results[index] = result
                if next < items.count {
                    let index = next
                    group.addTask { (index, try await operation(index, items[index])) }
                    next += 1
                }
            }
            return results.compactMap { $0 }
        }
    }
}
