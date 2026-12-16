import CoreGraphics
import Foundation
import ImageIO
import SharedKit
import UniformTypeIdentifiers

public nonisolated struct LocalDocumentImport: Sendable {
    public let workspace: StitchWorkspace
    public let images: [URL]

    public init(workspace: StitchWorkspace, images: [URL]) {
        self.workspace = workspace
        self.images = images
    }

    public enum Issue: LocalizedError, Equatable {
        case empty, unreadable, tooFew, tooMany

        public var errorDescription: String? {
            switch self {
            case .empty: "没有找到可导入的文件。请选择图片、含图片的文件夹，或在扫描页选择 PDF。"
            case .unreadable: "无法读取所选文件。请确认文件已下载且有访问权限，再试一次。"
            case .tooFew: "拼接需要至少两张图片。请选择更多图片，或选择含多张图片的文件夹。"
            case .tooMany: "一次最多导入 300 页或图片。请选择较少的文件。"
            }
        }
    }

    @concurrent
    public static func prepare(_ urls: [URL], allowsPDF: Bool, minimum: Int = 1) async throws -> Self {
        let workspace = try StitchWorkspace()
        var seen = Set<URL>()
        var batches: [(source: URL, pages: [URL])] = []
        var pageCount = 0
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isHiddenKey, .isSymbolicLinkKey]
        for root in urls.sorted(by: naturalOrder) {
            try Task.checkCancellation()
            let scoped = root.startAccessingSecurityScopedResource()
            defer { if scoped { root.stopAccessingSecurityScopedResource() } }
            let values = try root.resourceValues(forKeys: keys)
            let candidates = try values.isDirectory == true
                ? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys),
                                                          options: .skipsHiddenFiles).sorted(by: naturalOrder)
                : [root]
            for url in candidates {
                try Task.checkCancellation()
                let info = try url.resourceValues(forKeys: keys)
                guard info.isRegularFile == true, info.isHidden != true, info.isSymbolicLink != true,
                      !url.lastPathComponent.hasPrefix(".") else { continue }
                let type = UTType(filenameExtension: url.pathExtension.lowercased())
                let pdf = allowsPDF && type?.conforms(to: .pdf) == true
                guard pdf || type?.conforms(to: .image) == true else { continue }
                guard seen.insert(url.standardizedFileURL).inserted else { continue }
                guard pageCount < 300 else { throw Issue.tooMany }
                let staging = workspace.url.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
                let target = staging.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
                try FileManager.default.copyItem(at: url, to: target)
                if pdf {
                    guard let document = CGPDFDocument(target as CFURL), document.isUnlocked,
                          document.numberOfPages > 0 else { throw Issue.unreadable }
                    guard document.numberOfPages <= 300 - pageCount else { throw Issue.tooMany }
                    var pages: [URL] = []
                    for number in 1...document.numberOfPages {
                        try Task.checkCancellation()
                        let result = workspace.url.appending(path: UUID().uuidString + ".png")
                        guard let page = document.page(at: number) else { throw Issue.unreadable }
                        try autoreleasepool { try PDFPageRasterizer.render(page, to: result) }
                        pages.append(result)
                    }
                    try FileManager.default.removeItem(at: staging)
                    batches.append((url, pages))
                    pageCount += pages.count
                } else {
                    guard let source = CGImageSourceCreateWithURL(target as CFURL, nil),
                          CGImageSourceGetCount(source) > 0,
                          CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil else { throw Issue.unreadable }
                    batches.append((url, [target]))
                    pageCount += 1
                }
            }
        }
        let images = batches.sorted { naturalOrder($0.source, $1.source) }.flatMap(\.pages)
        guard !images.isEmpty else { throw Issue.empty }
        guard images.count >= minimum else { throw Issue.tooFew }
        return Self(workspace: workspace, images: images)
    }

    private static func naturalOrder(_ lhs: URL, _ rhs: URL) -> Bool {
        let result = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
        return result == .orderedSame ? lhs.path < rhs.path : result == .orderedAscending
    }

    public static func message(for error: Error) -> String {
        (error as? Issue ?? .unreadable).localizedDescription
    }
}
