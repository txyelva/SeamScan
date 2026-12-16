import Foundation
import UniformTypeIdentifiers

/// 图片导出格式。长图默认 PNG（无损，文字边缘清晰）；扫描页默认 JPEG。
public enum ImageFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case png
    case jpeg
    case heic

    public var id: String { rawValue }

    public var utType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .heic: "heic"
        }
    }

    public var displayName: String {
        switch self {
        case .png: "PNG（无损）"
        case .jpeg: "JPEG（体积小）"
        case .heic: "HEIC（体积最小）"
        }
    }
}
