// Run as an offline Swift script on macOS 26 or later. Does not build the App.
import Foundation
import ImageIO
import Vision

struct Line: Encodable {
    let text: String
    let centerY: Double
}

struct Result: Encodable {
    let file: String
    let request: String
    let seconds: Double
    let lines: [Line]
}

func lines(from observations: [RecognizedTextObservation]) -> [Line] {
    observations.compactMap { observation in
        guard let candidate = observation.topCandidates(1).first else { return nil }
        return Line(text: candidate.string, centerY: 1 - observation.boundingBox.cgRect.midY)
    }
}

let encoder = JSONEncoder()
for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    var documentRequest = RecognizeDocumentsRequest(.revision1)
    documentRequest.textRecognitionOptions.recognitionLanguages = [.init(identifier: "zh-Hans")]
    documentRequest.textRecognitionOptions.automaticallyDetectLanguage = false
    documentRequest.textRecognitionOptions.useLanguageCorrection = true
    documentRequest.barcodeDetectionOptions.enabled = false
    let start = ProcessInfo.processInfo.systemUptime
    let documents = try await documentRequest.perform(on: image)
    let documentSeconds = ProcessInfo.processInfo.systemUptime - start
    let documentLines = documents.flatMap { lines(from: $0.document.text.lines) }
    print(String(decoding: try encoder.encode(Result(file: url.lastPathComponent,
        request: "RecognizeDocumentsRequest", seconds: documentSeconds, lines: documentLines)), as: UTF8.self))

    var textRequest = RecognizeTextRequest(.revision3)
    textRequest.recognitionLanguages = [.init(identifier: "zh-Hans")]
    textRequest.recognitionLevel = .accurate
    textRequest.usesLanguageCorrection = true
    let textStart = ProcessInfo.processInfo.systemUptime
    let observations = try await textRequest.perform(on: image)
    let textSeconds = ProcessInfo.processInfo.systemUptime - textStart
    print(String(decoding: try encoder.encode(Result(file: url.lastPathComponent,
        request: "RecognizeTextRequest", seconds: textSeconds, lines: lines(from: observations))), as: UTF8.self))

    let legacy = VNRecognizeTextRequest()
    legacy.revision = VNRecognizeTextRequestRevision3
    legacy.recognitionLanguages = ["zh-Hans"]
    legacy.recognitionLevel = .accurate
    legacy.usesLanguageCorrection = true
    let legacyStart = ProcessInfo.processInfo.systemUptime
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([legacy])
    let legacySeconds = ProcessInfo.processInfo.systemUptime - legacyStart
    let legacyLines = (legacy.results ?? []).compactMap { observation -> Line? in
        guard let candidate = observation.topCandidates(1).first else { return nil }
        return Line(text: candidate.string, centerY: 1 - observation.boundingBox.midY)
    }
    print(String(decoding: try encoder.encode(Result(file: url.lastPathComponent,
        request: "VNRecognizeTextRequest", seconds: legacySeconds, lines: legacyLines)), as: UTF8.self))
}
