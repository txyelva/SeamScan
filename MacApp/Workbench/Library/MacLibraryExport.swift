import ImageIO
import ScanKit
import ScanSewAppCore
import UniformTypeIdentifiers

nonisolated enum MacLibraryExport {
    @concurrent
    static func savePDF(_ source: URL, to destination: URL) async throws {
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        try Data(contentsOf: source, options: .mappedIfSafe).write(to: destination, options: .atomic)
    }

    @concurrent
    static func saveText(_ pages: [String?], to destination: URL) async throws {
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        try PDFKitExporter().exportText(pageTexts: pages, to: destination)
    }

    struct Job: Sendable {
        let title: String
        let pages: [ScanExportPage]
        let originals: [URL]
    }

    @concurrent
    static func write(_ jobs: [Job], format: ScanExportFormat, to destination: URL) async throws -> URL {
        let files = FileManager.default
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        let suffix = UUID().uuidString.prefix(8)
        let staging = destination.appending(path: ".扫描文档-\(suffix)")
        let output = destination.appending(path: "扫描文档-\(suffix)")
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        for (index, job) in jobs.enumerated() {
            try Task.checkCancellation()
            let folder = staging.appending(path: "\(index + 1) - \(ScanExport.safeName(job.title))")
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            if case .images = format {
                for (page, url) in job.originals.enumerated() {
                    try Task.checkCancellation()
                    let target = folder.appending(path: "\(page + 1).png")
                    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let png = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil)
                    else { throw ScanError.exportFailed }
                    CGImageDestinationAddImageFromSource(png, source, 0, nil)
                    guard CGImageDestinationFinalize(png) else { throw ScanError.exportFailed }
                }
            } else {
                let export = try await ScanExport.makeFiles(title: job.title, pages: job.pages,
                    format: format, exporter: PDFKitExporter(), exportsDirectory: folder)
                for url in export.urls {
                    try files.moveItem(at: url, to: folder.appending(path: url.lastPathComponent))
                }
                try files.removeItem(at: export.folder)
            }
        }
        try files.moveItem(at: staging, to: output)
        return output
    }
}
