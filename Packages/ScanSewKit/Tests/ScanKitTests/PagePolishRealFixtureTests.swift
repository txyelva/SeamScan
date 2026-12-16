import CoreGraphics
import Foundation
import Testing
@testable import ScanKit

/// 6 张真机审片问题页的离线回归（夹具见 `PolishFixtures`；目录不存在时跳过）。
/// 本机必跑：输出改前 / 改后倾角、裁边、补纸、手指，并写验收对比图和 metrics.md 到 build/verification/book-page-polish/。
@Suite("整页修整：真书样本回归", .serialized, .enabled(if: PolishFixtures.available, "没有 build/user-fixtures/book-polish-20261208"))
struct PagePolishRealFixtureTests {
    struct Row {
        var sample: PolishFixtures.Sample
        var input: CGImage
        var result: PagePolish.Result
        var before: PagePolish.Skew?
        var after: PagePolish.Skew?
        var blue: (Int, Int)
        var red: (Int, Int)
        var seconds: Double
    }

    static func run(_ sample: PolishFixtures.Sample) throws -> Row {
        let input = try PolishFixtures.image(sample)
        let polish = PagePolish()
        let start = Date()
        let result = try polish.apply(to: input)
        let seconds = Date().timeIntervalSince(start)
        let a = try Stats(input), b = try Stats(result.image)
        return Row(sample: sample, input: input, result: result, before: polish.measureSkew(input),
                   after: polish.measureSkew(result.image), blue: (a.blue, b.blue), red: (a.sealRed, b.sealRed), seconds: seconds)
    }

    @Test("6 页真书：手指与床单角清掉、文字横平竖直、红印和正文不丢", arguments: PolishFixtures.samples.map(\.name))
    func polishesRealPages(name: String) throws {
        let sample = try #require(PolishFixtures.samples.first { $0.name == name })
        let row = try Self.run(sample)
        let r = row.result.report
        print("[polish] \(name) skew \(fmt(row.before?.degrees))° → \(fmt(row.after?.degrees))° source \(r.source) keystone \(r.keystone) shear \(fmt(r.shear)) aspect \(fmt(r.aspectScale)) fingers \(r.fingers) insets \(r.insets.map { fmt($0 * 100) }) filled \(fmt(r.filledFraction * 100))% gutter \(r.gutterTrimmed) blue \(row.blue.0)→\(row.blue.1) red \(row.red.0)→\(row.red.1) \(fmt(row.seconds * 1000)) ms")

        #expect(!row.result.needsRetake, "边缘拇指不应阻断保存")
        if sample.expectsSkew, let after = row.after {
            #expect(abs(after.degrees) < 0.5, "残余倾角 \(after.degrees)°")
        }
        // 床单（蓝格子）清干净；红印、红框不丢
        let area = row.result.image.width * row.result.image.height
        #expect(row.blue.1 * 1000 <= area, "蓝色残留 \(row.blue.1) px")
        if row.red.0 > 200 {
            #expect(Double(row.red.1) >= Double(row.red.0) * 0.9, "红色 \(row.red.0) → \(row.red.1)")
        }
        if let dir = PolishFixtures.outputDirectory {
            try PolishFixtures.writeJPEG(row.result.image, to: dir.appending(path: "\(name)-after.jpg"))
        }
    }

    @Test("验收材料：逐页对比图、总览、metrics.md")
    func writesVerification() throws {
        guard let dir = PolishFixtures.outputDirectory else { return }
        var compares: [CGImage] = []
        var lines = [
            "# 整页修整：6 页真书改前 / 改后",
            "",
            "样本：2026-12-08 Build 6/7 真机审片截图（iPhone 13 Pro Max，平装书），已套「扫描件」滤镜的屏幕截图裁出页面区域。",
            "倾角 = 文字行 / 竖排列 / 框线投影最尖锐的方向（`PagePolish.measureSkew`）；— = 插画、封面等没有可靠方向。",
            "",
            "| 页 | 问题 | 改前倾角 | 改后倾角 | 依据 | 梯形 | 剪切 | 比例 | 手指 | 裁边 左/上/右/下 % | 补纸 % | 邻页残边 | 蓝色 px 前→后 | 红印 / 红框 px 前→后 | 重拍 | 耗时 |",
            "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|",
        ]
        for (index, sample) in PolishFixtures.samples.enumerated() {
            let row = try Self.run(sample)
            let r = row.result.report
            lines.append("| \(sample.name) | \(sample.issues) | \(fmt(row.before?.degrees))° | \(fmt(row.after?.degrees))° | \(r.source) | \(r.keystone ? "是" : "—") | \(fmt(r.shear))° | \(fmt(r.aspectScale)) | \(r.fingers) | \(r.insets.map { fmt($0 * 100) }.joined(separator: " / ")) | \(fmt(r.filledFraction * 100)) | \(r.gutterTrimmed ? "裁掉" : "—") | \(row.blue.0) → \(row.blue.1) | \(row.red.0) → \(row.red.1) | \(r.needsRetake ? "是" : "否") | \(Int(row.seconds * 1000)) ms |")
            let title = "\(sample.name)  \(sample.issues)  倾角 \(fmt(row.before?.degrees))° → \(fmt(row.after?.degrees))°"
            let compare = try #require(PolishFixtures.compare(row.input, row.result.image, title: title))
            try PolishFixtures.writeJPEG(compare, to: dir.appending(path: String(format: "page-%02d-compare.jpg", index + 1)))
            compares.append(compare)
        }
        let overview = try #require(PolishFixtures.grid(compares, columns: 2, cellWidth: 1400))
        try PolishFixtures.writeJPEG(overview, to: dir.appending(path: "polish-compare-overview.jpg"), quality: 0.8)
        lines += ["", "耗时：macOS 单元测试（ScanKit -O），输入为截图裁出的页面（约 1100×1700），含全分辨率输出。", ""]
        try lines.joined(separator: "\n").write(to: dir.appending(path: "metrics.md"), atomically: true, encoding: .utf8)
    }

    private func fmt(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "—" }
}
