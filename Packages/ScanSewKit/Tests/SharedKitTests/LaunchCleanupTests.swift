import Foundation
import Testing
@testable import SharedKit

@Suite("启动清理（审查：导出临时文件、扩展残留草稿）")
struct LaunchCleanupTests {
    private let files = FileManager.default

    private func makeRoot() throws -> URL {
        let root = files.temporaryDirectory.appending(path: "LaunchCleanup-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// 把目录和其中所有文件的修改时间（以及创建时间）设到过去
    private func age(_ url: URL, by seconds: TimeInterval, creation: Bool = false) throws {
        let date = Date.now.addingTimeInterval(-seconds)
        var attributes: [FileAttributeKey: Any] = [.modificationDate: date]
        if creation { attributes[.creationDate] = date }
        if let enumerator = files.enumerator(at: url, includingPropertiesForKeys: nil) {
            for case let item as URL in enumerator { try files.setAttributes(attributes, ofItemAtPath: item.path) }
        }
        try files.setAttributes(attributes, ofItemAtPath: url.path)
    }

    @Test("导出临时目录：启动前留下的工作目录和画布文件全部删掉，启动后新建的不动")
    func clearsExportsFromBeforeLaunch() throws {
        let container = try makeRoot()
        defer { try? files.removeItem(at: container) }
        let exports = container.appending(path: AppGroup.Directory.exports.rawValue, directoryHint: .isDirectory)
        let oldWorkspace = exports.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: oldWorkspace, withIntermediateDirectories: true)
        try Data(count: 4096).write(to: oldWorkspace.appending(path: "scansew-canvas-1.raw"))
        try Data([1]).write(to: oldWorkspace.appending(path: "01.png"))
        let oldShare = exports.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: oldShare, withIntermediateDirectories: true)
        try Data([1]).write(to: oldShare.appending(path: "扫描文档.pdf"))
        try age(oldWorkspace, by: 600, creation: true)
        try age(oldShare, by: 30, creation: true)

        let launchedAt = Date.now.addingTimeInterval(-1)
        // 启动后马上从通知打开了长图编辑：工作目录在清理前就建好了
        let fresh = exports.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: fresh, withIntermediateDirectories: true)
        try Data([1]).write(to: fresh.appending(path: "01.png"))

        LaunchCleanup.run(container: container, launchedAt: launchedAt)
        #expect(!files.fileExists(atPath: oldWorkspace.path))
        #expect(!files.fileExists(atPath: oldShare.path))
        #expect(files.fileExists(atPath: fresh.appending(path: "01.png").path))
    }

    @Test("Inbox：一小时没动的草稿删掉；正在录制的草稿、已就绪的任务不动")
    func removesOnlyStaleDrafts() throws {
        let container = try makeRoot()
        defer { try? files.removeItem(at: container) }
        let inbox = InboxStore(root: container.appending(path: AppGroup.Directory.inbox.rawValue, directoryHint: .isDirectory))

        // 被系统杀掉的录制：两小时前最后一次写入，扩展进程已经没了（锁被内核释放）
        let killed = try inbox.begin()
        try Data([1]).write(to: killed.directory.appending(path: "keyframe-001.png"))
        try age(killed.directory, by: 2 * 3600)
        killed.releaseLock()

        // 正在录制：目录和关键帧都是两小时前的，尾帧刚刚原地覆盖过（覆盖已有文件不会更新目录的修改时间）
        let recording = try inbox.begin()
        try Data([1]).write(to: recording.directory.appending(path: "keyframe-001.png"))
        try Data([1]).write(to: recording.directory.appending(path: "tail.png"))
        try age(recording.directory, by: 2 * 3600)
        let tail = try FileHandle(forWritingTo: recording.directory.appending(path: "tail.png"))
        try tail.write(contentsOf: Data([2]))
        try tail.close()
        let directoryDate = try #require(try recording.directory.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        #expect(Date.now.timeIntervalSince(directoryDate) > 3600, "覆盖文件不应改目录时间，否则这条用例测不到")

        // 刚开始录制、还没有任何帧
        let started = try inbox.begin()

        // 已就绪、用户还没打开的任务：再旧也不能删
        let ready = try inbox.begin()
        try Data([1]).write(to: ready.directory.appending(path: "01.png"))
        try inbox.publish(ready, manifest: InboxManifest(kind: .screenshots, imageFileNames: ["01.png"]))
        try age(container.appending(path: AppGroup.Directory.inbox.rawValue).appending(path: ready.id.uuidString), by: 3 * 24 * 3600)

        LaunchCleanup.run(container: container, launchedAt: .now)
        #expect(!files.fileExists(atPath: killed.directory.path))
        #expect(files.fileExists(atPath: recording.directory.appending(path: "tail.png").path))
        #expect(files.fileExists(atPath: recording.directory.appending(path: "keyframe-001.png").path))
        #expect(files.fileExists(atPath: started.directory.path))
        #expect(inbox.pending().map(\.id) == [ready.id])
    }

    @Test("直播暂停一小时以上：扩展还持有的旧草稿保留，同样旧但已被遗弃的草稿删掉")
    func keepsDraftStillHeldByExtension() throws {
        let container = try makeRoot()
        defer { try? files.removeItem(at: container) }
        let inbox = InboxStore(root: container.appending(path: AppGroup.Directory.inbox.rawValue, directoryHint: .isDirectory))

        let paused = try inbox.begin()
        try Data([1]).write(to: paused.directory.appending(path: "keyframe-001.png"))
        try age(paused.directory, by: 2 * 3600)

        let abandoned = try inbox.begin()
        try Data([1]).write(to: abandoned.directory.appending(path: "keyframe-001.png"))
        try age(abandoned.directory, by: 2 * 3600)
        abandoned.releaseLock()

        // 旧版本扩展留下的、没有锁文件的草稿
        let legacy = try inbox.begin()
        legacy.releaseLock()
        try files.removeItem(at: legacy.directory.appending(path: InboxStore.DraftLock.fileName))
        try age(legacy.directory, by: 2 * 3600)

        LaunchCleanup.run(container: container, launchedAt: .now)
        #expect(files.fileExists(atPath: paused.directory.appending(path: "keyframe-001.png").path), "扩展还在用的草稿被删了")
        #expect(!files.fileExists(atPath: abandoned.directory.path))
        #expect(!files.fileExists(atPath: legacy.directory.path))

        // 录制结束后照常发布，锁文件不进任务，之后的清理不碰它
        try inbox.publish(paused, manifest: InboxManifest(
            kind: .broadcastKeyframes, imageFileNames: ["keyframe-001.png"], analysisJSON: Data([1])
        ))
        let job = try #require(inbox.pending().first)
        #expect(job.id == paused.id)
        #expect(try files.contentsOfDirectory(atPath: job.images[0].deletingLastPathComponent().path).sorted() == ["keyframe-001.png", "manifest.json"])
        LaunchCleanup.run(container: container, launchedAt: .now.addingTimeInterval(3 * 3600))
        #expect(inbox.pending().map(\.id) == [paused.id])
    }

    @Test("锁文件读不了时保守保留草稿")
    func keepsDraftWhenLockUnreadable() throws {
        let container = try makeRoot()
        defer { try? files.removeItem(at: container) }
        let inbox = InboxStore(root: container.appending(path: AppGroup.Directory.inbox.rawValue, directoryHint: .isDirectory))
        let draft = try inbox.begin()
        draft.releaseLock()
        let lock = draft.directory.appending(path: InboxStore.DraftLock.fileName)
        try age(draft.directory, by: 2 * 3600)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: lock.path)
        defer { try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lock.path) }
        // 改权限会动锁文件的 ctime 但不动 mtime，草稿仍算「一小时没改动」
        LaunchCleanup.run(container: container, launchedAt: .now)
        #expect(files.fileExists(atPath: draft.directory.path))
    }

    @Test("草稿内有不能遍历的目录时无法判定过期，保留整份草稿")
    func keepsDraftWhenChildDirectoryCannotBeEnumerated() throws {
        let container = try makeRoot()
        defer { try? files.removeItem(at: container) }
        let inbox = InboxStore(root: container.appending(path: AppGroup.Directory.inbox.rawValue, directoryHint: .isDirectory))
        let draft = try inbox.begin()
        draft.releaseLock()
        let unreadable = draft.directory.appending(path: "nested", directoryHint: .isDirectory)
        try files.createDirectory(at: unreadable, withIntermediateDirectories: false)
        let frame = draft.directory.appending(path: "01.png")
        try Data([1]).write(to: frame)
        try age(draft.directory, by: 2 * 3600)
        try Data([2]).write(to: unreadable.appending(path: "new-frame.png"))
        try files.setAttributes(
            [.posixPermissions: 0o300, .modificationDate: Date.now.addingTimeInterval(-2 * 3600)],
            ofItemAtPath: unreadable.path
        )
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.path) }

        #expect(InboxStore.latestModification(draft.directory) == nil)
        #expect(inbox.removeStaleDrafts() == 0)
        #expect(try Data(contentsOf: frame) == Data([1]))
    }

    @Test("目录不存在或为空时什么都不做")
    func missingDirectoriesAreFine() throws {
        let container = try makeRoot()
        defer { try? files.removeItem(at: container) }
        LaunchCleanup.run(container: container, launchedAt: .now)
        #expect(LaunchCleanup.clearExports(in: container.appending(path: "nope"), createdBefore: .now) == 0)
        #expect(InboxStore(root: container.appending(path: "nope")).removeStaleDrafts() == 0)
    }
}
