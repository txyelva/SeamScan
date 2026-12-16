import CoreGraphics
import Foundation
import StitchKit

public struct MaskedFileImageSource: StitchImageSource {
    private let files: FileImageSource
    private let mask: NoiseMask

    public init(_ urls: [URL], mask: NoiseMask) {
        files = FileImageSource(urls)
        self.mask = mask
    }

    public var count: Int { files.count }
    public func pixelSize(at index: Int) throws -> CGSize { try files.pixelSize(at: index) }
    public func image(at index: Int) throws -> CGImage { try files.image(at: index) }

    public func fullResolutionAnalysisImage(at index: Int) throws -> CGImage {
        try mask.apply(to: image(at: index))
    }

    public func analysisImage(at index: Int, width: Int) throws -> CGImage {
        let image = try fullResolutionAnalysisImage(at: index)
        return try InMemoryImageSource([image]).analysisImage(at: 0, width: width)
    }
}
