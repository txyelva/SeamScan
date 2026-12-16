import Compression
import CoreGraphics
import CoreText
import Foundation

public enum ReplicaTypeface {
    // CGFont is immutable. The two faces are initialized once and only read by exporters.
    nonisolated(unsafe) private static let regular = load("Regular")
    nonisolated(unsafe) private static let semibold = load("SemiBold")

    /// Writes the bundled serif and PDF em dash faces as plain TTF files for the offline HTML renderer.
    /// Existing files of the right size are kept.
    public static func installFontFiles(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for face in ["ScanSewNotoSerifSC", "ScanSewPDFEmDash"] {
            for weight in ["Regular", "SemiBold"] {
                let name = "\(face)-\(weight)"
                let target = directory.appending(path: "\(name).ttf")
                guard let data = decompressed(name) else { throw ScanError.exportFailed }
                if let size = try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber,
                   size.intValue == data.count { continue }
                try data.write(to: target, options: .atomic)
            }
        }
    }

    private static func load(_ weight: String) -> CGFont? {
        guard let data = decompressed("ScanSewNotoSerifSC-\(weight)"), let provider = CGDataProvider(data: data as CFData),
              let font = CGFont(provider) else { return nil }
        CTFontManagerRegisterGraphicsFont(font, nil)
        return font
    }

    private static func decompressed(_ name: String) -> Data? {
        guard let url = Bundle.module.url(forResource: "\(name).ttf", withExtension: "deflate"),
              let compressed = try? Data(contentsOf: url), compressed.count > 4 else { return nil }
        let size = compressed.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard (1...16_000_000).contains(size) else { return nil }
        var data = Data(count: size)
        let decoded = data.withUnsafeMutableBytes { output in
            compressed.withUnsafeBytes { input in
                compression_decode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, size,
                                          input.bindMemory(to: UInt8.self).baseAddress! + 4, compressed.count - 4,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        return decoded == size ? data : nil
    }

    public static func make(appearance: ReflowStyle.Paper, size: CGFloat, bold: Bool) throws -> CTFont {
        if appearance == .modern {
            let name = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
            return CTFontCreateWithName(name as CFString, size, nil)
        }
        guard let font = bold ? semibold : regular else { throw ScanError.exportFailed }
        return CTFontCreateWithGraphicsFont(font, size, nil, nil)
    }
}
