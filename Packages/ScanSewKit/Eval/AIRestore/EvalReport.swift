#if os(macOS) && DEBUG
import Foundation

struct SampleResult: Codable {
    let id: String
    let title: String
    let milliseconds: Int
    let mockRequests: Int?
    let scores: [Score]
    let grade: Grade

    init(id: String, title: String, milliseconds: Int, mockRequests: Int?, scores: [Score]) {
        self.id = id
        self.title = title
        self.milliseconds = milliseconds
        self.mockRequests = mockRequests
        self.scores = scores
        grade = scores.compactMap(\.grade).max() ?? .fail
    }
}

struct DimensionSummary: Codable {
    let dimension: Dimension
    let mean: Double?
    let applicableCases: Int
}

struct EvalGroup: Codable {
    let id: String
    let cases: [SampleResult]
    let milliseconds: Int
    let pass: Int
    let warn: Int
    let fail: Int
    let passRate: Double
    let dimensions: [DimensionSummary]

    init(id: String, cases: [SampleResult]) {
        self.id = id
        self.cases = cases
        milliseconds = cases.reduce(0) { $0 + $1.milliseconds }
        let counts = Dictionary(grouping: cases, by: \.grade).mapValues(\.count)
        pass = counts[.pass, default: 0]
        warn = counts[.warn, default: 0]
        fail = counts[.fail, default: 0]
        passRate = 100 * Double(pass) / Double(max(1, cases.count))
        dimensions = Dimension.allCases.map { dimension in
            let values = cases.flatMap(\.scores).filter { $0.dimension == dimension }.compactMap(\.value)
            return DimensionSummary(dimension: dimension,
                                    mean: values.isEmpty ? nil : values.reduce(0, +) / Double(values.count),
                                    applicableCases: values.count)
        }
    }
}

struct DimensionDelta: Codable {
    let group: String
    let sample: String
    let dimension: Dimension
    let score: Double
    let baseline: Double
    let delta: Double
}

struct EvalReport: Codable {
    static let schemaVersion = 1

    let schema: Int
    let revision: String
    let corpusSHA256: String
    let environment: String
    let mode: String
    let realAIRequests: Int?
    let groups: [EvalGroup]
    let baseline: String
    let differences: [DimensionDelta]
    let findings: [String]
    let pass: Int
    let warn: Int
    let fail: Int
    let passRate: Double
    let milliseconds: Int

    static func make(revision: String, corpus: String, mode: String, groups: [EvalGroup], baseline prior: EvalReport?) -> Self {
        var differences: [DimensionDelta] = []
        var findings: [String] = []
        for group in groups {
            let old = prior?.groups.first { $0.id == group.id }
            for sample in group.cases {
                let previous = old?.cases.first { $0.id == sample.id }
                for score in sample.scores {
                    if let value = score.value {
                        let reference = prior == nil ? score.dimension.pass :
                            previous?.scores.first { $0.dimension == score.dimension }?.value
                        if let reference {
                            differences.append(.init(group: group.id, sample: sample.id, dimension: score.dimension,
                                                     score: value, baseline: reference, delta: value - reference))
                        }
                    }
                    if score.grade == .warn || score.grade == .fail {
                        let detail = score.details.isEmpty ? "低于通过门槛" : score.details.joined(separator: "；")
                        findings.append("[\(group.id) / \(sample.id)] \(score.dimension.title) \(score.grade!.rawValue) — \(detail)")
                    }
                }
            }
        }
        let results = groups.flatMap(\.cases)
        let passed = results.filter { $0.grade == .pass }.count
        return Self(schema: schemaVersion, revision: revision, corpusSHA256: corpus,
                    environment: ProcessInfo.processInfo.operatingSystemVersionString, mode: mode,
                    realAIRequests: mode == "live" ? nil : 0, groups: groups,
                    baseline: prior.map { "实测报告 \($0.revision)" } ?? "Golden Set 通过门槛",
                    differences: differences, findings: findings, pass: passed,
                    warn: results.filter { $0.grade == .warn }.count,
                    fail: results.filter { $0.grade == .fail }.count,
                    passRate: 100 * Double(passed) / Double(max(1, results.count)),
                    milliseconds: groups.reduce(0) { $0 + $1.milliseconds })
    }

    func write(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: directory.appending(path: "report.json"), options: .atomic)
        try markdown.write(to: directory.appending(path: "report.md"), atomically: true, encoding: .utf8)
    }

    var markdown: String {
        var lines = [
            "# ScanSew AI 还原 PDF Eval",
            "",
            "- 模式 \(mode) · 提交 \(revision) · \(environment)",
            "- Golden Set SHA-256 `\(corpusSHA256)`",
            "- \(pass) Pass / \(warn) Warn / \(fail) Fail · 通过率 \(format(passRate))% · \(milliseconds) ms",
            "- " + (realAIRequests.map { "真实 AI 请求 \($0) 次" } ?? "已启用真模型传输，实际 HTTP 次数未计量"),
            "- 差异参照 \(baseline)"
        ]
        let dimensions = Dimension.allCases.map(\.title).joined(separator: " | ")
        lines += ["", "| 评测组 | 用例 | 通过率 | \(dimensions) | 耗时 ms |",
                  "|" + String(repeating: " --- |", count: 10)]
        for group in groups {
            let values = group.dimensions.map { format($0.mean) }.joined(separator: " | ")
            lines.append("| \(cell(group.id)) | \(group.cases.count) | \(format(group.passRate))% | \(values) | \(group.milliseconds) |")
        }
        for group in groups {
            lines += ["", "## \(group.id)", "", "| 用例 | 状态 | \(dimensions) | Mock 请求 | 耗时 ms |",
                      "|" + String(repeating: " --- |", count: 10)]
            for sample in group.cases {
                let scores = Dimension.allCases.map { dimension in
                    format(sample.scores.first { $0.dimension == dimension }?.value)
                }.joined(separator: " | ")
                lines.append("| \(cell(sample.id)) · \(cell(sample.title)) | \(sample.grade.rawValue) | \(scores) | \(sample.mockRequests.map(String.init) ?? "—") | \(sample.milliseconds) |")
            }
        }
        lines += ["", "## 与基线的差异", ""]
        let changes = differences.filter { abs($0.delta) > 0.0001 }
        if changes.isEmpty {
            lines.append("可比评分无差异。")
        } else {
            for change in changes {
                let signed = change.delta > 0 ? "+" : ""
                lines.append("- \(change.group) / \(change.sample) / \(change.dimension.title) · \(format(change.baseline)) → \(format(change.score))（\(signed)\(format(change.delta))）")
            }
        }
        lines += ["", "## 发现的问题", ""]
        lines += findings.isEmpty ? ["本次评分未触发问题。"] : findings.map { "- " + $0 }
        lines += ["", "分数为 0–100。— 表示该场景不适用。若有 Fail，命令返回 1。", ""]
        return lines.joined(separator: "\n")
    }

    private func format(_ value: Double?) -> String { value.map { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "—" }

    private func cell(_ value: String) -> String {
        value.replacingOccurrences(of: "|", with: "&#124;").replacingOccurrences(of: "\n", with: " ")
    }
}
#endif
