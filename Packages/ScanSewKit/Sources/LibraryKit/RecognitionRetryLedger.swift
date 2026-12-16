import Foundation

/// 文字识别的失败账本：同一页连续失败 `maximumFailures` 次（或图片文件已经不在）就不再在回到前台时自动重试。
/// 用户在文档详情里点「继续识别文字」仍会清零重来。
///
/// 没有账本时，识别一直失败的页 `recognizedText` 永远是 nil，每次回到前台都会重新识别一遍（耗电、占 Vision）。
/// 记在 UserDefaults 里而不是文库数据库：不改 SwiftData 结构，避免升级时迁移失败。识别成功或页面删除后条目自然失效。
public struct RecognitionRetryLedger: @unchecked Sendable {
    public static let maximumFailures = 3

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "ocrFailureCounts") {
        self.defaults = defaults
        self.key = key
    }

    private var counts: [String: Int] {
        get { defaults.dictionary(forKey: key) as? [String: Int] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: key) }
    }

    /// 还要不要自动识别这一页
    public func shouldRetry(_ pageID: UUID) -> Bool {
        (counts[pageID.uuidString] ?? 0) < Self.maximumFailures
    }

    public func failures(_ pageID: UUID) -> Int { counts[pageID.uuidString] ?? 0 }

    /// 识别失败一次
    public func recordFailure(_ pageID: UUID) {
        counts[pageID.uuidString] = min(Self.maximumFailures, failures(pageID) + 1)
    }

    /// 图片文件不存在等不可能自己恢复的情况：直接停
    public func giveUp(_ pageID: UUID) {
        counts[pageID.uuidString] = Self.maximumFailures
    }

    /// 识别成功、或用户主动要求再识别一次：清掉记录（只数「连续」失败）
    public func reset(_ pageID: UUID) {
        guard counts[pageID.uuidString] != nil else { return }
        counts[pageID.uuidString] = nil
    }
}
