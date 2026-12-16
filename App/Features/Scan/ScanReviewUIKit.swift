import ImageIO
import ScanKit
import ScanSewAppCore
import UIKit

extension UIImage.Orientation {
    nonisolated var exifOrientation: CGImagePropertyOrientation {
        switch self {
        case .up: .up
        case .upMirrored: .upMirrored
        case .down: .down
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .right: .right
        case .rightMirrored: .rightMirrored
        case .left: .left
        @unknown default: .up
        }
    }

    nonisolated init(exifOrientation: CGImagePropertyOrientation) {
        switch exifOrientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        case .left: self = .left
        @unknown default: self = .up
        }
    }
}

extension ScanReviewImage {
    fileprivate init?(_ image: UIImage) {
        guard let raster = image.cgImage else { return nil }
        self.init(raster, orientation: image.imageOrientation.exifOrientation)
    }
}

extension ScanReviewModel {
    convenience init(pageCount: Int, defaultFilter: ScanFilter, loadPage: @escaping (Int) -> UIImage) {
        self.init(pageCount: pageCount, defaultFilter: defaultFilter) { ScanReviewImage(loadPage($0)) }
    }

    convenience init(captures: [ScanCapture], defaultFilter: ScanFilter) {
        self.init(captures: captures.map { capture in
            ScanReviewCapture(detection: capture.detection, mode: capture.mode) {
                ScanReviewImage(capture.loadOriginal())
            }
        }, defaultFilter: defaultFilter)
    }

    func preview(for page: DraftPage, using enhancer: any ImageEnhancing) async throws
        -> (image: UIImage, needsRetake: Bool)
    {
        let result = try await previewCGImage(for: page, using: enhancer)
        return (UIImage(cgImage: result.image), result.needsRetake)
    }

    func sourcePreview(for page: DraftPage) async throws -> UIImage {
        UIImage(cgImage: try await sourcePreviewCGImage(for: page))
    }

    func thumbnail(for page: DraftPage) async throws -> UIImage {
        UIImage(cgImage: try await thumbnailCGImage(for: page))
    }

    func fullOriginal(for page: DraftPage, maxDimension: CGFloat = 1600) async throws -> UIImage {
        UIImage(cgImage: try await fullOriginalCGImage(for: page, maxDimension: maxDimension))
    }
}
