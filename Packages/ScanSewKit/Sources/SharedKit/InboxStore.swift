import Foundation

public struct InboxManifest: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case screenshots, broadcastKeyframes
    }

    public let kind: Kind
    public let createdAt: Date
    public let imageFileNames: [String]
    public let analysisJSON: Data?

    public init(kind: Kind, createdAt: Date = .now, imageFileNames: [String], analysisJSON: Data? = nil) {
        self.kind = kind
        self.createdAt = createdAt
        self.imageFileNames = imageFileNames
        self.analysisJSON = analysisJSON
    }
}

public struct InboxJob: Sendable {
    public let id: UUID
    public let manifest: InboxManifest
    public let images: [URL]
}

public struct InboxStore: Sendable {
    public struct Draft: Sendable {
        public let id: UUID
        public let directory: URL
        /// 扩展在草稿整个生命周期持有的文件锁（见 `DraftLock`）。草稿值被丢弃或进程退出时自动释放
        let lock: DraftLock

        /// 模拟扩展被系统杀掉：放掉锁，草稿目录留在原地（只给测试用）
        func releaseLock() { lock.release() }
    }

    /// 活动草稿的跨进程锁：草稿目录里的 `.active.lock` 上的 `flock(LOCK_EX)`。
    /// 直播暂停或长时间不交帧时草稿可以一小时没有文件改动，启动清理靠这把锁区分「还在用」和「被杀后遗弃」。
    /// 锁跟着打开的文件描述走，扩展进程被系统杀掉时内核自动释放，不会留下死锁。
    final class DraftLock: @unchecked Sendable {
        static let fileName = ".active.lock"
        private let state = NSLock()
        private var descriptor: Int32

        /// 拿不到锁返回 nil（只在新建草稿时调用，正常不会失败）
        init?(directory: URL) {
            let fd = open(directory.appending(path: Self.fileName).path(percentEncoded: false), O_RDWR | O_CREAT, 0o600)
            guard fd >= 0 else { return nil }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                return nil
            }
            descriptor = fd
        }

        func release() {
            state.withLock {
                guard descriptor >= 0 else { return }
                close(descriptor)
                descriptor = -1
            }
        }

        deinit { release() }
    }

    public enum Issue: LocalizedError {
        case sharedContainerUnavailable
        case invalidJob

        public var errorDescription: String? {
            switch self {
            case .sharedContainerUnavailable: "无法使用共享空间。请在主 App 里用「录屏转长图」。"
            case .invalidJob: "这份待编辑长图已失效，请重新导入。"
            }
        }
    }

    let root: URL
    /// 扩展写入中的草稿目录名前缀；发布时整体改名为任务 id
    static let draftPrefix = ".draft-"

    public init(root: URL) {
        self.root = root
    }

    public static func shared() throws -> Self {
        guard let container = AppGroup.sharedContainerURL else { throw Issue.sharedContainerUnavailable }
        return Self(root: container.appending(path: AppGroup.Directory.inbox.rawValue, directoryHint: .isDirectory))
    }

    public func begin() throws -> Draft {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        let directory = root.appending(path: "\(Self.draftPrefix)\(id.uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        guard let lock = DraftLock(directory: directory) else {
            try? FileManager.default.removeItem(at: directory)
            Log.app.error("无法锁定草稿目录")
            throw Issue.sharedContainerUnavailable
        }
        return Draft(id: id, directory: directory, lock: lock)
    }

    public func publish(_ draft: Draft, manifest: InboxManifest) throws {
        _ = try images(manifest, directory: draft.directory)
        try JSONEncoder().encode(manifest).write(to: manifestURL(draft.directory), options: .atomic)
        // 锁文件不进已就绪的任务；描述符在改名完成后才关，期间草稿一直受保护
        try? FileManager.default.removeItem(at: draft.directory.appending(path: DraftLock.fileName))
        try FileManager.default.moveItem(at: draft.directory, to: directory(draft.id))
        draft.releaseLock()
    }

    public func discard(_ draft: Draft) {
        try? FileManager.default.removeItem(at: draft.directory)
        draft.releaseLock()
    }

    public func pending() -> [InboxJob] {
        let items = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )
        return (items ?? []).compactMap { url in
            guard let id = UUID(uuidString: url.lastPathComponent) else { return nil }
            return try? load(id)
        }.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    public func load(_ id: UUID) throws -> InboxJob {
        let directory = directory(id)
        // 目录和清单同样来自扩展。先核对类型，再读取内容。
        let folder = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard folder.isDirectory == true, folder.isSymbolicLink == false else { throw Issue.invalidJob }
        let url = manifestURL(directory)
        try requireFile(url)
        let manifest = try JSONDecoder().decode(InboxManifest.self, from: Data(contentsOf: url))
        return InboxJob(id: id, manifest: manifest, images: try images(manifest, directory: directory))
    }

    public func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: directory(id))
    }

    private func directory(_ id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func manifestURL(_ directory: URL) -> URL {
        directory.appending(path: "manifest.json")
    }

    private func requireFile(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false else { throw Issue.invalidJob }
    }

    private func images(_ manifest: InboxManifest, directory: URL) throws -> [URL] {
        let names = manifest.imageFileNames
        guard (1...300).contains(names.count), Set(names).count == names.count else { throw Issue.invalidJob }
        if manifest.kind == .broadcastKeyframes, manifest.analysisJSON == nil { throw Issue.invalidJob }
        return try names.map { name in
            guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
                  name != "manifest.json"
            else { throw Issue.invalidJob }
            let url = directory.appending(path: name)
            try requireFile(url)
            return url
        }
    }
}
