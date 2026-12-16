import CoreGraphics
import Foundation
import ImageIO
import Vision

public enum ReflowOCR {
    public static let languages = ["zh-Hans", "zh-Hant", "en-US"]

    /// Returns boxes in the oriented image's normalized coordinates, with origin at bottom left.
    /// When cropping or laying out the result, use the same upright image.
    public static func recognize(_ image: CGImage, orientation: CGImagePropertyOrientation = .up)
        throws -> [RecognizedText.Line]
    {
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image, orientation: orientation).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first,
                  !candidate.string.isEmpty else { return nil }
            return .init(text: candidate.string, boundingBox: observation.boundingBox,
                         confidence: Double(candidate.confidence))
        }
    }
}
