import CoreGraphics
import Foundation
import Vision

/// 本机文字识别。
public protocol TextRecognizing: Sendable {
    /// - Parameter languages: BCP-47 语言代码，按优先级排列，例如 ["zh-Hans", "en-US"]。
    func recognize(_ image: CGImage, languages: [String]) async throws -> RecognizedText
}

public struct VisionTextRecognizer: TextRecognizing {
    public static let defaultLanguages = ["zh-Hans", "en-US"]
    private let maximumDimension: Int?

    public init() {
        maximumDimension = nil
    }

    /// Uses Vision revision 3 and caps the recognition raster's long edge.
    public init(classicMaximumDimension: Int) {
        maximumDimension = classicMaximumDimension
    }

    @concurrent
    public func recognize(_ image: CGImage, languages: [String] = defaultLanguages) async throws -> RecognizedText {
        try Task.checkCancellation()
        let languages = languages.isEmpty ? Self.defaultLanguages : languages
        guard let maximumDimension else {
            return try await recognizeModern(image, languages: languages)
        }
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages
        do {
            let raster = recognitionRaster(image, maximumDimension: maximumDimension)
            try VNImageRequestHandler(cgImage: raster, options: [:]).perform([request])
            try Task.checkCancellation()
            let lines: [RecognizedText.Line] = (request.results ?? []).compactMap { observation in
                guard let candidate = observation.topCandidates(1).first,
                      !candidate.string.isEmpty else { return nil }
                return RecognizedText.Line(text: candidate.string, boundingBox: observation.boundingBox,
                                           confidence: Double(candidate.confidence),
                                           characterBounds: Self.characterBounds(candidate))
            }
            return RecognizedText(lines: Self.readingOrder(lines))
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ScanError.recognitionFailed
        }
    }

    private func recognizeModern(_ image: CGImage, languages: [String]) async throws -> RecognizedText {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages.map { Locale.Language(identifier: $0) }
        do {
            let observations = try await request.perform(on: image)
            try Task.checkCancellation()
            let lines: [RecognizedText.Line] = observations.compactMap { observation in
                guard let candidate = observation.topCandidates(1).first,
                      !candidate.string.isEmpty else { return nil }
                return RecognizedText.Line(text: candidate.string, boundingBox: observation.boundingBox.cgRect,
                                           confidence: Double(candidate.confidence))
            }
            return RecognizedText(lines: Self.readingOrder(lines))
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ScanError.recognitionFailed
        }
    }

    private static func characterBounds(_ candidate: VNRecognizedText) -> [CGRect]? {
        let text = candidate.string
        guard text.count > 1, text.count <= 160,
              !text.contains(where: \.isWhitespace) else { return nil }
        var bounds: [CGRect] = []
        for index in text.indices {
            let range = index..<text.index(after: index)
            guard let box = (try? candidate.boundingBox(for: range))?.boundingBox,
                  !box.isEmpty, box.midX > (bounds.last?.midX ?? -.infinity) else { return nil }
            bounds.append(box)
        }
        return bounds
    }

    private func recognitionRaster(_ image: CGImage, maximumDimension: Int) -> CGImage {
        guard maximumDimension > 0,
              max(image.width, image.height) > maximumDimension else { return image }
        // The entire page is sampled without cropping or padding. Vision's
        // normalized boxes therefore also describe the full-resolution input.
        return PageRaster(image, maxLongSide: maximumDimension)?.makeImage() ?? image
    }

    private static func readingOrder(_ lines: [RecognizedText.Line]) -> [RecognizedText.Line] {
        let topToBottom = lines.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var sorted: [RecognizedText.Line] = []
        var row: [RecognizedText.Line] = []
        for line in topToBottom {
            if let first = row.first {
                let distance = first.boundingBox.midY - line.boundingBox.midY
                let tolerance = min(first.boundingBox.height, line.boundingBox.height) * 0.5
                if distance > tolerance {
                    sorted.append(contentsOf: row.sorted { $0.boundingBox.minX < $1.boundingBox.minX })
                    row.removeAll(keepingCapacity: true)
                }
            }
            row.append(line)
        }
        sorted.append(contentsOf: row.sorted { $0.boundingBox.minX < $1.boundingBox.minX })
        return sorted
    }
}
