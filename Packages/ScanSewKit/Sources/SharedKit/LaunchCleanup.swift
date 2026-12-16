import Foundation

/// 启动时清理上次没删掉的临时文件（App 或扩展被系统杀掉时 `deinit` / `defer` 都不会执行）。
/// 只删可以重新生成的东西，失败只记日志，不影响 App 使用。在后台低优先级执行。
public enum LaunchCleanup {
    /// 草稿多久没有任何改动才算是被杀掉的扩展留下的。录制中关键帧和尾帧会不断写入，修改时间一直在更新。
    public static let staleDraftAge: TimeInterval = 60 * 60

    /// 清理 App Group 容器：导出临时目录里启动前留下的条目；Inbox 里一小时没改动的草稿。
    public static func run(container: URL = AppGroup.containerURL, launchedAt: Date) {
        let exports = clearExports(
            in: container.appending(path: AppGroup.Directory.exports.rawValue, directoryHint: .isDirectory),
            createdBefore: launchedAt
        )
        let drafts = InboxStore(root: container.appending(path: AppGroup.Directory.inbox.rawValue, directoryHint: .isDirectory))
            .removeStaleDrafts(now: launchedAt)
        if exports + drafts > 0 { Log.app.info("启动清理：导出临时文件 \(exports) 项，未完成的草稿 \(drafts) 个") }
    }

    /// 删除导出临时目录里在 `cutoff` 之前创建的条目。启动后新建的（例如从通知直接打开长图编辑）不动。
    @discardableResult
    public static func clearExports(in directory: URL, createdBefore cutoff: Date) -> Int {
        let files = FileManager.default
        guard let items = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey]) else {
            return 0
        }
        var removed = 0
        for item in items {
            let created = (try? item.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantFuture
            guard created < cutoff else { continue }
            do {
                try files.removeItem(at: item)
                removed += 1
            } catch {
                Log.app.error("无法删除导出临时文件：\(error.localizedDescription)")
            }
        }
        return removed
    }
}

public extension InboxStore {
    /// 删除 `staleAfter` 秒内没有任何改动、而且没有扩展持有的 `.draft-*`（扩展被系统杀掉时留下的）。
    /// 时间按目录和其中所有文件里最新的修改时间；还被扩展锁着的（直播暂停、长时间不交帧）、锁或目录读不了的都保留。已就绪的任务不动。
    @discardableResult
    func removeStaleDrafts(staleAfter age: TimeInterval = LaunchCleanup.staleDraftAge, now: Date = .now) -> Int {
        let files = FileManager.default
        guard let items = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return 0
        }
        var removed = 0
        for item in items where item.lastPathComponent.hasPrefix(Self.draftPrefix) {
            guard let latest = Self.latestModification(item), now.timeIntervalSince(latest) > age else { continue }
            // 扩展还持有锁（直播暂停、长时间不交帧）就不动；拿到锁后重查一次时间再删，删完才放锁
            guard let lock = Self.lockAbandonedDraft(item) else { continue }
            defer { if lock >= 0 { close(lock) } }
            guard let again = Self.latestModification(item), now.timeIntervalSince(again) > age else { continue }
            do {
                try files.removeItem(at: item)
                removed += 1
            } catch {
                Log.app.error("无法删除未完成的草稿：\(error.localizedDescription)")
            }
        }
        return removed
    }

    /// 草稿已经没人持有时返回拿到的锁描述符（没有锁文件的旧草稿返回 -1）；还被持有或读取出错返回 nil（保守保留）
    private static func lockAbandonedDraft(_ directory: URL) -> Int32? {
        let path = directory.appending(path: DraftLock.fileName).path(percentEncoded: false)
        let fd = open(path, O_RDWR)
        if fd < 0 { return errno == ENOENT ? -1 : nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    /// 目录本身和其中所有文件里最新的修改时间；读不到时返回 nil（不删）
    internal static func latestModification(_ directory: URL) -> Date? {
        let key: URLResourceKey = .contentModificationDateKey
        guard var latest = (try? directory.resourceValues(forKeys: [key]))?.contentModificationDate else { return nil }
        var unreadableEntry = false
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [key],
            errorHandler: { _, _ in
                unreadableEntry = true
                return false
            }
        ) else { return nil }
        for case let url as URL in enumerator {
            guard let date = (try? url.resourceValues(forKeys: [key]))?.contentModificationDate else { return nil }
            latest = max(latest, date)
        }
        return unreadableEntry ? nil : latest
    }
}
