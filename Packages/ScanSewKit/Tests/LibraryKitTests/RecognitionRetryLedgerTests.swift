import Foundation
import Testing
@testable import LibraryKit

@Suite("文字识别失败上限（审查第 8 条）")
struct RecognitionRetryLedgerTests {
    private func makeLedger() throws -> (RecognitionRetryLedger, UserDefaults, String) {
        let suite = "RecognitionRetryLedgerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (RecognitionRetryLedger(defaults: defaults), defaults, suite)
    }

    @Test("同一页连续失败 3 次后不再自动重试，别的页不受影响")
    func stopsAfterThreeConsecutiveFailures() throws {
        let (ledger, defaults, suite) = try makeLedger()
        defer { defaults.removePersistentDomain(forName: suite) }
        let page = UUID(), other = UUID()
        for attempt in 1...RecognitionRetryLedger.maximumFailures {
            #expect(ledger.shouldRetry(page), "第 \(attempt) 次之前应当还能重试")
            ledger.recordFailure(page)
        }
        #expect(!ledger.shouldRetry(page))
        ledger.recordFailure(page)
        #expect(ledger.failures(page) == RecognitionRetryLedger.maximumFailures)
        #expect(ledger.shouldRetry(other))
    }

    @Test("中间成功一次就重新计数（只数连续失败）")
    func successResetsCount() throws {
        let (ledger, defaults, suite) = try makeLedger()
        defer { defaults.removePersistentDomain(forName: suite) }
        let page = UUID()
        ledger.recordFailure(page)
        ledger.recordFailure(page)
        ledger.reset(page)
        ledger.recordFailure(page)
        ledger.recordFailure(page)
        #expect(ledger.shouldRetry(page))
    }

    @Test("图片不存在时直接停")
    func giveUpStopsImmediately() throws {
        let (ledger, defaults, suite) = try makeLedger()
        defer { defaults.removePersistentDomain(forName: suite) }
        let page = UUID()
        ledger.giveUp(page)
        #expect(!ledger.shouldRetry(page))
    }

    @Test("失败次数在 App 重启后仍然有效")
    func persistsAcrossLaunches() throws {
        let (ledger, defaults, suite) = try makeLedger()
        defer { defaults.removePersistentDomain(forName: suite) }
        let page = UUID()
        for _ in 0..<RecognitionRetryLedger.maximumFailures { ledger.recordFailure(page) }
        #expect(!RecognitionRetryLedger(defaults: defaults).shouldRetry(page))
    }
}
