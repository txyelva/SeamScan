import CoreGraphics
import Foundation
import ScanKit

public struct SnippetOCR: Sendable {
    public enum Format: Sendable { case original, merged }
    private let recognizer: any TextRecognizing

    public init(recognizer: any TextRecognizing = VisionTextRecognizer()) {
        self.recognizer = recognizer
    }

    public func recognize(_ image: CGImage, format: Format = .original) async throws -> String {
        let result = try await recognizer.recognize(image, languages: VisionTextRecognizer.defaultLanguages)
        return Self.format(result.lines.map(\.text).joined(separator: "\n"), as: format)
    }

    public static func format(_ text: String, as format: Format) -> String {
        guard format == .merged else { return text }
        return text.components(separatedBy: .newlines).reduce(into: "") { result, line in
            let row = line.trimmingCharacters(in: .whitespaces)
            guard let first = row.first else { return }
            if let last = result.last, !isCJK(last), !isCJK(first), !first.isPunctuation {
                result += " "
            }
            result += row
        }
    }

    private static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            (0x3000...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value)
                || (0xFF00...0xFFEF).contains($0.value) || (0x20000...0x323AF).contains($0.value)
        }
    }
}
