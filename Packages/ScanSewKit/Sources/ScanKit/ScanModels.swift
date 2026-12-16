import CoreGraphics
import Foundation

/// 扫描页滤镜。
public enum ScanFilter: String, CaseIterable, Codable, Sendable, Identifiable {
    /// 原色：只做透视校正
    case original
    /// 扫描件（默认）：去阴影、纸变白、字变黑，插图和印章保留颜色。rawValue 沿用旧名，兼容已保存的设置
    case enhanced
    /// 灰度：先去阴影再去颜色
    case grayscale
    /// 黑白：先去阴影再二值化，阴影里的字不会被切碎
    case blackWhite

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: "原色"
        case .enhanced: "扫描件"
        case .grayscale: "灰度"
        case .blackWhite: "黑白"
        }
    }
}

/// 一页的 OCR 结果。
public struct RecognizedText: Equatable, Codable, Sendable {
    public struct Line: Equatable, Codable, Sendable {
        public var text: String
        /// 归一化坐标（0...1），原点在左下角，与 Vision 一致。写 PDF 文字层时换算。
        public var boundingBox: CGRect
        public var confidence: Double
        /// Optional bounds in Character order, used to position selectable PDF text.
        public var characterBounds: [CGRect]?

        public init(text: String, boundingBox: CGRect, confidence: Double, characterBounds: [CGRect]? = nil) {
            self.text = text
            self.boundingBox = boundingBox
            self.confidence = confidence
            self.characterBounds = characterBounds
        }
    }

    public var lines: [Line]
    /// The app has mapped these lines from its canonical OCR raster to the saved page.
    public var isCanonicalBookOCR: Bool?

    public init(lines: [Line], isCanonicalBookOCR: Bool? = nil) {
        self.lines = lines
        self.isCanonicalBookOCR = isCanonicalBookOCR
    }

    /// 按阅读顺序拼好的全文。
    public var plainText: String { lines.map(\.text).joined(separator: "\n") }

    public static let empty = RecognizedText(lines: [])
}

public enum ScanError: Error, Equatable, Sendable {
    case processingFailed
    case noDocumentFound
    case recognitionFailed
    case exportFailed
    case notImplemented(String)
}
