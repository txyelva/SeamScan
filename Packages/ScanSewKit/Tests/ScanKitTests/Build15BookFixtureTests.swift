#if os(macOS)
import AppKit
private typealias FixtureFont = NSFont
#elseif os(iOS)
import UIKit
private typealias FixtureFont = UIFont
#endif
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import SharedKit
@testable import ScanKit
import Testing
import UniformTypeIdentifiers

@Suite("Build 15 真实书页")
struct Build15BookFixtureTests {
    @Test("真实扫描 10 页：复刻 PDF 的正文满行和段尾实际字号一致")
    func realBook() async throws {
        #if os(iOS)
        let root = URL.documentsDirectory.appending(path: "build15-input", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        #else
        guard let path = ProcessInfo.processInfo.environment["SCANSEW_BUILD15_FIXTURE"] else { return }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        #endif
        let review = root.deletingLastPathComponent().appending(path: "build15-review")
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        let sources = (0..<10).map { index in
            root.appending(path: String(format: "source-pages/page-%03d.jpg", index))
        }
        for (index, source) in sources.enumerated() {
            try autoreleasepool {
                let image = try ImageFile.load(source)
                let result = try PagePolish().apply(to: image, options: .init(cleanEdges: true, straighten: index == 0))
                if index == 0 { #expect(result.image === image, "Cover pixels must be untouched") }
                if index >= 4 { #expect(result.report.filledFraction > 0, "Missing edge repair on page \(index + 1)") }
                if index == 8 {
                    let before = try #require(PageRaster(image))
                    let after = try #require(PageRaster(result.image))
                    try #require(before.width == after.width && before.height == after.height)
                    var changedInk = 0
                    for y in (before.height * 77 / 100)..<(before.height * 87 / 100) {
                        for x in (before.width * 24 / 100)..<(before.width * 44 / 100) {
                            let offset = (y * before.width + x) * 4
                            if before.pixels[offset] < 120 && after.pixels[offset] > 180 {
                                changedInk += 1
                            }
                        }
                    }
                    #expect(changedInk == 0, "The last body lines must survive edge cleanup")
                }
                let url = review.appending(path: "scan-after-\(index + 1).png")
                let target = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(target, result.image, nil)
                #expect(CGImageDestinationFinalize(target))
                print("[build15] scan page \(index + 1) filled=\(result.report.filledFraction) insets=\(result.report.insets)")
            }
        }
        let book = try await ReflowPipeline().prepareReplica(sources: sources)
        let output = review.appending(path: "replica-after.pdf")
        let ranges = try await book.write(to: output)
        #expect(ranges.pdfPageRanges == (1...10).map { $0...$0 })
        let pdf = try #require(PDFDocument(url: output))
        let pages = try #require(book.replicaPages)
        #expect(pdf.page(at: 0)?.string?.isEmpty != false, "Cover must be drawn as artwork")
        for index in [4, 5, 8] {
            let page = try #require(pdf.page(at: index))
            let bounds = page.bounds(for: .mediaBox)
            let frames = ReplicaPDFExporter.placements(for: pages[index], canvas: bounds.size)
            if index == 8 {
                let header = zip(pages[index].lines, frames).filter {
                    $0.0.original.hasPrefix("002") || $0.0.original.localizedCaseInsensitiveContains("BLOO")
                }.sorted { $0.0.box.minX < $1.0.box.minX }
                print("[build15] replica p9 header \(header.map { "\($0.0.original) \($0.0.box) -> \($0.1.frame)" })")
                try #require(header.count == 2)
                #expect(header[0].1.frame.maxX < header[1].1.frame.minX)
                let ink = try header.map { fragment in
                    let match = try #require(pdf.findString(fragment.0.original, withOptions: [])
                        .first(where: { $0.pages.contains(page) }))
                    return match.bounds(for: page)
                }
                let clearance = ink[1].minX - ink[0].maxX
                #expect(clearance > 1)
                #expect(abs(ink[1].midY - ink[0].midY) < 1)
                print("[build15] replica p9 actual header gap=\(clearance)")
            }
            let body = zip(pages[index].lines, frames).filter { $0.1.body }
            #expect(body.count >= 15)
            #expect(body.contains { $0.1.alignment == .original })
            #expect(body.contains { $0.1.alignment == .full })
            var actualSizes: [CGFloat] = []
            for (line, frame) in body {
                let selection = try #require(page.selection(for: frame.frame.insetBy(dx: -1, dy: -frame.frame.height * 0.2)))
                let attributes = try #require(selection.attributedString)
                #expect(attributes.length > 0, "Missing PDF body line \(index + 1).\(line.id)")
                var sizes: [CGFloat] = []
                attributes.enumerateAttribute(.font, in: NSRange(location: 0, length: attributes.length)) { value, _, _ in
                    if let font = value as? FixtureFont { sizes.append(font.pointSize) }
                }
                #expect(!sizes.isEmpty, "Missing PDF font for body line \(index + 1).\(line.id)")
                actualSizes += sizes
            }
            let low = try #require(actualSizes.min())
            let high = try #require(actualSizes.max())
            #expect(high - low < 0.01)
            print("[build15] replica page \(index + 1) body=\(body.count) min=\(low) max=\(high)")
        }
    }
}
