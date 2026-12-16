import ScanSewAppCore
import CoreGraphics
import Foundation
import Testing
@testable import ScanSew

@MainActor
struct LocalDocumentImportTests {
    @Test func stagesNaturallySortedUniqueImagesAndCleansUp() async throws {
        let original = try StitchWorkspace()
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+Xv1sAAAAASUVORK5CYII="))
        let second = original.url.appending(path: "2.png")
        let tenth = original.url.appending(path: "10.png")
        try png.write(to: second)
        try png.write(to: tenth)
        try png.write(to: original.url.appending(path: "._1.png"))
        try Data().write(to: original.url.appending(path: ".DS_Store"))
        var staged: LocalDocumentImport? = try await LocalDocumentImport.prepare(
            [original.url, tenth], allowsPDF: false, minimum: 2
        )
        let batch = try #require(staged?.workspace.url)
        let paths = try #require(staged?.images)
        #expect(paths.map(\.lastPathComponent) == ["2.png", "10.png"])
        try FileManager.default.removeItem(at: original.url)
        #expect(try paths.allSatisfy { try Data(contentsOf: $0) == png })
        staged = nil
        #expect(!FileManager.default.fileExists(atPath: batch.path))
    }

    @Test func importsPDFPagesInOrder() async throws {
        let original = try StitchWorkspace()
        let url = original.url.appending(path: "document.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 80, height: 100)
        let context = try #require(CGContext(url as CFURL, mediaBox: &bounds, nil))
        for value in [0.2, 0.8] {
            context.beginPDFPage(nil)
            context.setFillColor(gray: value, alpha: 1)
            context.fill(bounds)
            context.endPDFPage()
        }
        context.closePDF()
        let batch = try await LocalDocumentImport.prepare([url], allowsPDF: true)
        #expect(batch.images.count == 2)
        #expect(try Data(contentsOf: batch.images[0]) != Data(contentsOf: batch.images[1]))
    }

    @Test func emptyFolderReturnsActionableError() async throws {
        let empty = try StitchWorkspace()
        await #expect(throws: LocalDocumentImport.Issue.empty) {
            _ = try await LocalDocumentImport.prepare([empty.url], allowsPDF: false)
        }
    }
}
