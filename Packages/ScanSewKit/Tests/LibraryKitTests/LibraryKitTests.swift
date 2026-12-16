import CoreGraphics
import Foundation
import SwiftData
import Testing
@testable import LibraryKit

@Suite("文库")
@MainActor
struct LibraryKitTests {
    @Test("页面图片路径按「文档/页面」组织")
    func pathConvention() {
        let doc = UUID(), page = UUID()
        #expect(LibraryStore.originalImagePath(documentID: doc, pageID: page) == "\(doc.uuidString)/\(page.uuidString)-original.jpg")
    }

    @Test("默认标题以「扫描」开头")
    func defaultTitle() {
        #expect(ScanDocument.defaultTitle().hasPrefix("扫描 "))
    }

    @Test("两页顺序、文件、标题和全文搜索，删除时一并清除")
    func createAndDelete() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansew-lib-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(inMemory: true, rootDirectory: root)
        let image = try makePage()
        let document = try await store.createDocument(title: "双页合同", pageImages: [image, image])
        #expect(document.orderedPages.map(\.order) == [0, 1])
        for page in document.orderedPages {
            #expect(FileManager.default.fileExists(atPath: store.url(forRelativePath: page.originalImagePath).path))
        }
        document.orderedPages[1].recognizedText = "ScanSew 2026"
        try store.context.save()
        #expect(try store.search("合同").map(\.id) == [document.id])
        #expect(try store.search(" scansew ").map(\.id) == [document.id])
        let folder = store.directory(for: document)
        try store.delete(document)
        #expect(try store.search("").isEmpty)
        #expect(try store.context.fetchCount(FetchDescriptor<ScanPage>()) == 0)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("第二页失败时清除第一张图，也不产生文库记录")
    func partialWriteRollsBack() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansew-lib-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(inMemory: true, rootDirectory: root)
        store.context.autosaveEnabled = false
        let unrelated = ScanDocument(title: "其他待保存文档")
        store.context.insert(unrelated)
        await #expect(throws: CocoaError.self) {
            _ = try await store.createDocument(pageCount: 2) { index in
                if index == 1 { throw CocoaError(.fileWriteOutOfSpace) }
                return try makePage()
            }
        }
        #expect(try store.search("").map(\.id) == [unrelated.id])
        #expect(store.context.hasChanges)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test("数据库保存失败时撤销插入和删除，并恢复图片目录")
    func databaseSaveFailureRollsBack() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansew-readonly-\(UUID())")
        let images = root.appending(path: "Scans", directoryHint: .isDirectory)
        let database = root.appending(path: "library.store")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = try makePage()
        let seededID: UUID
        do {
            let writable = ModelConfiguration(schema: LibraryStore.schema, url: database)
            let store = try LibraryStore(configuration: writable, rootDirectory: images)
            seededID = try await store.createDocument(title: "已保存的文档", pageImages: [image]).id
        }

        let readOnly = ModelConfiguration(schema: LibraryStore.schema, url: database, allowsSave: false)
        let store = try LibraryStore(configuration: readOnly, rootDirectory: images)
        store.context.autosaveEnabled = false
        let seeded = try #require(try store.search("已保存").first)
        #expect(seeded.id == seededID)
        let page = try #require(seeded.orderedPages.first)
        let pageID = page.id
        let imageURL = store.url(forRelativePath: page.originalImagePath)
        let originalData = try Data(contentsOf: imageURL)

        await #expect(throws: (any Error).self) {
            _ = try await store.createDocument(title: "保存失败的文档", pageImages: [image])
        }
        #expect(!store.context.hasChanges)
        #expect(store.context.insertedModelsArray.isEmpty)
        #expect(try store.search("保存失败").isEmpty)
        #expect(try store.context.fetchCount(FetchDescriptor<ScanPage>()) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: images.path) == [seededID.uuidString])

        #expect(throws: (any Error).self) { try store.delete(seeded) }
        #expect(!store.context.hasChanges)
        #expect(store.context.deletedModelsArray.isEmpty)
        #expect(try store.search("").map(\.id) == [seededID])
        #expect(try store.search("").first?.orderedPages.map(\.id) == [pageID])
        #expect(try Data(contentsOf: imageURL) == originalData)
        #expect(try FileManager.default.contentsOfDirectory(atPath: images.path) == [seededID.uuidString])
    }

    @Test("OCR 保存失败的页面仍可重试，已有识别结果保留")
    func recognitionSaveFailureKeepsPagePending() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansew-ocr-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = root.appending(path: "library.store")
        let images = root.appending(path: "Scans", directoryHint: .isDirectory)
        let writable = ModelConfiguration(schema: LibraryStore.schema, url: database)
        let image = try makePage()
        let layout = Data("OCR layout".utf8)

        do {
            let store = try LibraryStore(configuration: writable, rootDirectory: images)
            let document = try await store.createDocument(title: "两页样本", pageImages: [image, image])
            let first = try #require(document.orderedPages.first)
            try store.saveRecognition(text: "已经保存", layout: layout, for: first)
        }

        do {
            let readOnly = ModelConfiguration(schema: LibraryStore.schema, url: database, allowsSave: false)
            let store = try LibraryStore(configuration: readOnly, rootDirectory: images)
            store.context.autosaveEnabled = false
            let document = try #require(try store.search("").first)
            let pending = try #require(document.orderedPages.last)
            #expect(throws: (any Error).self) {
                try store.saveRecognition(text: "重试文字", layout: layout, for: pending)
            }
            #expect(pending.recognizedText == nil)
            #expect(pending.recognizedTextLayout == nil)
            #expect(document.orderedPages.filter { $0.recognizedText == nil }.map(\.id) == [pending.id])
            #expect(document.orderedPages.first?.recognizedText == "已经保存")
            #expect(!store.context.hasChanges)
            #expect(store.context.changedModelsArray.isEmpty)
            #expect(try store.search("重试文字").isEmpty)
        }

        let store = try LibraryStore(configuration: writable, rootDirectory: images)
        let document = try #require(try store.search("").first)
        let pending = try #require(document.orderedPages.first { $0.recognizedText == nil })
        try store.saveRecognition(text: "重试文字", layout: layout, for: pending)
        #expect(pending.recognizedTextLayout == layout)
        #expect(document.orderedPages.allSatisfy { $0.recognizedText != nil })
        #expect(try store.search("重试文字").map(\.id) == [document.id])
    }

    @Test("中断删除后，根据已提交的文库状态恢复或清理图片")
    func recoversInterruptedDeletion() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "scansew-interrupted-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        let images = root.appending(path: "Scans", directoryHint: .isDirectory)
        let configuration = ModelConfiguration(schema: LibraryStore.schema, url: root.appending(path: "library.store"))
        let keptID: UUID
        let removedID: UUID
        let pageFile: URL
        do {
            let store = try LibraryStore(configuration: configuration, rootDirectory: images)
            let kept = try await store.createDocument(title: "仍该保留", pageImages: [makePage()])
            let removed = try await store.createDocument(title: "已经删除", pageImages: [makePage()])
            keptID = kept.id
            removedID = removed.id
            let page = try #require(kept.pages.first)
            pageFile = store.url(forRelativePath: page.originalImagePath)
            for document in [kept, removed] {
                try files.moveItem(
                    at: store.directory(for: document),
                    to: images.appending(path: ".delete-\(document.id.uuidString)")
                )
            }
            try store.context.transaction { store.context.delete(removed) }
        }

        let reopened = try LibraryStore(configuration: configuration, rootDirectory: images)
        #expect(try reopened.search("").map(\.id) == [keptID])
        #expect(try reopened.document(withID: removedID) == nil)
        #expect(files.fileExists(atPath: pageFile.path))
        #expect(try files.contentsOfDirectory(atPath: images.path) == [keptID.uuidString])
    }

    /// 审查发现（2026-12-07）：磁盘数据库打不开时 App 退回内存库，但图片目录仍是真实的文库目录。
    /// 内存库里没有任何文档，恢复中断删除时会把本该恢复的 `.delete-<id>` 目录当成已删除清掉，图片永久丢失。
    @Test("内存库（数据库打不开时的退路）不清理真实目录里中断删除的图片")
    func inMemoryStoreKeepsInterruptedDeletion() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "scansew-fallback-\(UUID())")
        let staged = root.appending(path: ".delete-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: staged, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let page = staged.appending(path: "page-original.jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: page)

        _ = try LibraryStore(inMemory: true, rootDirectory: root)
        #expect(files.fileExists(atPath: page.path), "中断删除的图片被内存库清掉了")
    }

    private func makePage() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return try #require(context.makeImage())
    }
}
