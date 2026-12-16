import Foundation

#if os(macOS) && DEBUG
import AppKit
import ScanKit

struct LiveProvider {
    struct Configuration: Decodable {
        let name: String
        let api: VisionAPI
        let baseURL: String
        let model: String
        let keyEnvironment: String
    }

    let provider: VisionProvider
    let model: String
    let key: String
    var id: String { "\(provider.name) / \(model)" }

    static func load(_ url: URL) throws -> [Self] {
        let items = try JSONDecoder().decode([Configuration].self, from: Data(contentsOf: url))
        guard !items.isEmpty else { throw EvalError("真模型模式需要至少一个供应商配置") }
        let providers = try items.map { item in
            let provider = VisionProvider(name: item.name, group: .custom, api: item.api, baseURL: item.baseURL)
            _ = try provider.endpoint()
            guard !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !item.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  item.keyEnvironment.range(of: #"^[A-Z_][A-Z_0-9]*$"#, options: .regularExpression) != nil,
                  let key = ProcessInfo.processInfo.environment[item.keyEnvironment],
                  !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw EvalError("缺少供应商名称、模型 ID 或有效的密钥环境变量")
            }
            return Self(provider: provider, model: item.model, key: key)
        }
        guard Set(providers.map(\.id)).count == providers.count else { throw EvalError("供应商与模型名称重复") }
        return providers
    }
}

private struct EvalOptions {
    enum Mode: String { case offline, live, counterexample }
    let mode: Mode
    let reports: URL
    let work: URL
    let revision: String
    let baseline: URL?
    let providerFile: URL?

    init(_ args: [String]) throws {
        var live = false
        var negative = false
        var values: [String: String] = [:]
        var remaining = args[...]
        while let flag = remaining.popFirst() {
            switch flag {
            case "--live" where !live: live = true
            case "--negative-control" where !negative: negative = true
            case "--reports", "--work", "--revision", "--baseline", "--providers":
                guard values[flag] == nil, let value = remaining.popFirst(), !value.hasPrefix("--"), !value.isEmpty else {
                    throw EvalError("\(flag) 需要一个值且只能指定一次")
                }
                values[flag] = value
            default: throw EvalError("未知或重复参数 \(flag)")
            }
        }
        guard live == (values["--providers"] != nil), !(live && negative),
              !(negative && values["--baseline"] != nil),
              let reports = values["--reports"], let work = values["--work"], let revision = values["--revision"] else {
            throw EvalError("请使用 scripts/eval-ai-restore.sh --help 核对运行参数")
        }
        self.mode = live ? .live : (negative ? .counterexample : .offline)
        self.reports = URL(fileURLWithPath: reports)
        self.work = URL(fileURLWithPath: work)
        self.revision = revision
        baseline = values["--baseline"].map { URL(fileURLWithPath: $0) }
        providerFile = values["--providers"].map { URL(fileURLWithPath: $0) }
    }
}
#endif

@main
struct EvalCommand {
    @MainActor
    static func main() async {
        #if os(macOS) && DEBUG
        do {
            let options = try EvalOptions(Array(CommandLine.arguments.dropFirst()))
            let (set, corpus) = try GoldenSet.load()
            let providers = try options.providerFile.map(LiveProvider.load) ?? []
            let groupIDs = options.mode == .live ? providers.map(\.id) : ["Offline Mock"]
            let baseline = try options.baseline.map { url in
                try JSONDecoder().decode(EvalReport.self, from: Data(contentsOf: url))
            }
            let samples = set.cases.filter { sample in
                switch options.mode {
                case .offline: true
                case .live: sample.kind.live
                case .counterexample: sample.id == "chinese-book"
                }
            }
            guard !samples.isEmpty else { throw EvalError("当前模式没有样本") }
            if let baseline {
                guard baseline.schema == EvalReport.schemaVersion, baseline.mode == options.mode.rawValue,
                      baseline.corpusSHA256 == corpus,
                      Set(baseline.groups.map(\.id)) == Set(groupIDs),
                      baseline.groups.allSatisfy({ Set($0.cases.map(\.id)) == Set(samples.map(\.id)) }) else {
                    throw EvalError("基线报告的版本、模式、Golden Set 或评测组不匹配")
                }
            }
            NSApplication.shared.setActivationPolicy(.prohibited)
            let pageByID = Dictionary(uniqueKeysWithValues: set.pages.map { ($0.id, $0) })
            var groups: [EvalGroup] = []
            for (index, group) in groupIDs.enumerated() {
                var results: [SampleResult] = []
                for sample in samples {
                    let pages = sample.pages.compactMap { pageByID[$0] }
                    let directory = options.work.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: directory) }
                    let result = await evaluate(sample, pages: pages, root: directory, mode: options.mode,
                                                provider: options.mode == .live ? providers[index] : nil)
                    results.append(result)
                    print("\(result.grade.rawValue.padding(toLength: 5, withPad: " ", startingAt: 0))  \(sample.id)  \(result.milliseconds) ms")
                }
                groups.append(EvalGroup(id: group, cases: results))
            }
            let report = EvalReport.make(revision: options.revision, corpus: corpus, mode: options.mode.rawValue,
                                         groups: groups, baseline: baseline)
            try report.write(to: options.reports)
            print("\n" + report.markdown)
            print("报告目录 \(options.reports.path)")
            exit(report.fail > 0 ? 1 : 0)
        } catch {
            FileHandle.standardError.write(Data("Eval 启动或写入失败：\(error.localizedDescription)\n".utf8))
            exit(2)
        }
        #else
        FileHandle.standardError.write(Data("AIRestoreEval 需要 macOS Debug SwiftPM。\n".utf8))
        exit(2)
        #endif
    }

    #if os(macOS) && DEBUG
    @MainActor
    private static func evaluate(_ sample: GoldenCase, pages: [GoldenPage], root: URL,
                                 mode: EvalOptions.Mode, provider: LiveProvider?) async -> SampleResult {
        let start = ContinuousClock.now
        let scores: [Score]
        let mockRequests: Int?
        do {
            let evidence: EvalEvidence
            switch mode {
            case .live:
                guard let provider else { throw EvalError("真模型模式缺少供应商配置") }
                evidence = try await EvalPipeline.live(pages, root: root, configuration: provider)
            case .offline, .counterexample:
                evidence = try await EvalPipeline.offline(sample, pages: pages, root: root,
                                                           negativeControl: mode == .counterexample)
            }
            scores = EvalGraders.score(sample, golden: pages, evidence: evidence)
            mockRequests = evidence.mockRequests
        } catch {
            scores = Dimension.allCases.map { dimension in
                dimension == .recovery
                    ? Score(dimension, value: 0, details: ["评测执行错误：\(error.localizedDescription)"])
                    : Score(dimension, value: nil, details: ["评测执行中断"])
            }
            mockRequests = nil
        }
        let duration = start.duration(to: .now).components
        let milliseconds = Int(duration.seconds) * 1000 + Int(duration.attoseconds / 1_000_000_000_000_000)
        return SampleResult(id: sample.id, title: sample.title, milliseconds: milliseconds,
                            mockRequests: mockRequests, scores: scores)
    }
    #endif
}
