import AppKit
import ImageIO
import UniformTypeIdentifiers

struct CaptureFile: Sendable {
    let image: CGImage
    let png: Data
    let filename: String

    @concurrent
    static func make(_ image: CGImage) async throws -> Self {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let timestamp = formatter.string(from: .now)
        return try Self(image: image, png: encode(image, as: .png), filename: "天衣无缝_\(timestamp).png")
    }

    nonisolated static func encode(_ image: CGImage, as type: UTType, quality: Double? = nil) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        let options = quality.map { [kCGImageDestinationLossyCompressionQuality as String: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}

enum PasteboardService {
    static func copyPNG(_ data: Data) throws {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setData(data, forType: .png) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func copy(_ file: CaptureFile) async throws {
        let tiff = try await Task.detached { try CaptureFile.encode(file.image, as: .tiff) }.value
        let item = NSPasteboardItem()
        item.setData(file.png, forType: .png)
        item.setData(tiff, forType: .tiff)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { throw CocoaError(.fileWriteUnknown) }
    }
}
