import Foundation
import SharedKit
import Testing

@Suite("待编辑任务交接（M3-2）")
struct InboxStoreTests {
    @Test("拒绝指向任务外部的目录、清单和图片", arguments: ["", "manifest.json", "01.png"])
    func rejectsLinkedComponents(component: String) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let inbox = InboxStore(root: root)
        let draft = try inbox.begin()
        try Data([1]).write(to: draft.directory.appending(path: "01.png"))
        try inbox.publish(draft, manifest: InboxManifest(kind: .screenshots, imageFileNames: ["01.png"]))
        let folder = root.appending(path: draft.id.uuidString)
        let item = component.isEmpty ? folder : folder.appending(path: component)
        let target = root.appending(path: "moved")
        try files.moveItem(at: item, to: target)
        try files.createSymbolicLink(at: item, withDestinationURL: target)
        #expect(throws: InboxStore.Issue.self) { try inbox.load(draft.id) }
        #expect(inbox.pending().isEmpty)
    }

    @Test("只列出已发布的有效任务，图片保持原始顺序")
    func publishesAtomically() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = InboxStore(root: root)
        let draft = try inbox.begin()
        try Data([3]).write(to: draft.directory.appending(path: "03.png"))
        try Data([1]).write(to: draft.directory.appending(path: "01.png"))
        #expect(inbox.pending().isEmpty)
        try inbox.publish(draft, manifest: InboxManifest(
            kind: .broadcastKeyframes, imageFileNames: ["03.png", "01.png"], analysisJSON: Data([42])
        ))
        let job = try #require(inbox.pending().first)
        #expect(job.id == draft.id)
        #expect(job.images.map(\.lastPathComponent) == ["03.png", "01.png"])
        #expect(job.manifest.analysisJSON == Data([42]))
        inbox.remove(job.id)
        #expect(inbox.pending().isEmpty)
    }

    @Test("分享图片以给定次序保存，留给主 App 检测拼缝")
    func shareKeepsAttachmentOrder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = InboxStore(root: root)
        let draft = try inbox.begin()
        let names = ["image-002", "image-001"]
        for name in names { try Data([1]).write(to: draft.directory.appending(path: name)) }
        try inbox.publish(draft, manifest: InboxManifest(kind: .screenshots, imageFileNames: names))
        let pending = try inbox.load(draft.id)
        #expect(pending.images.map(\.lastPathComponent) == names)
        #expect(pending.manifest.kind == .screenshots)
        #expect(pending.manifest.analysisJSON == nil)
    }

    @Test("路径跳转和未完成的任务不会发布")
    func rejectsInvalidManifest() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = InboxStore(root: root)
        let draft = try inbox.begin()
        #expect(throws: InboxStore.Issue.self) {
            try inbox.publish(draft, manifest: InboxManifest(kind: .screenshots, imageFileNames: ["../image.png"]))
        }
        #expect(throws: InboxStore.Issue.self) {
            try inbox.publish(draft, manifest: InboxManifest(kind: .broadcastKeyframes, imageFileNames: ["image.png"]))
        }
        #expect(inbox.pending().isEmpty)
    }
}
