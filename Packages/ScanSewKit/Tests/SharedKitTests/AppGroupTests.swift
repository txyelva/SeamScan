#if os(macOS)
import Foundation
@testable import SharedKit
import Testing

struct AppGroupTests {
    @Test func missingGroupUsesApplicationSupport() {
        #expect(AppGroup.identifier == nil)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let expected = support.appending(path: Bundle.main.bundleIdentifier ?? "ScanSew", directoryHint: .isDirectory)
        #expect(AppGroup.containerURL == expected)
    }

    @Test func fallbackCreatesAnAppSpecificDirectory() throws {
        let fileManager = FileManager.default
        let identifier = "ScanSew-AppGroupTests-\(UUID())"
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let expected = support.appending(path: identifier, directoryHint: .isDirectory)
        defer { try? fileManager.removeItem(at: expected) }

        #expect(!fileManager.fileExists(atPath: expected.path))
        let actual = AppGroup.macFallbackContainerURL(bundleIdentifier: identifier)
        #expect(actual == expected)
        let values = try actual.resourceValues(forKeys: [.isDirectoryKey])
        #expect(values.isDirectory == true)
    }
}
#endif
