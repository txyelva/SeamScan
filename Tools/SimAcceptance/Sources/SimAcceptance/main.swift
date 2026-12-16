import AcceptanceModel
import CoreGraphics
import CoreText
import Darwin
import Foundation
import SharedKit
import StitchKit

private let groups = [
    ("settings-home", 5), ("settings-general", 5), ("safari-article", 9),
    ("repeated-list", 5), ("short-overlap", 2), ("bottom-bounce", 2),
    // M1-overlay-bar：iOS 26 悬浮标签栏（半透明、不通栏，内容从下面透出）
    ("floating-shortcuts", 4), ("floating-photos", 4), ("floating-health", 4),
]
private let pixelTolerance = 3

private struct SeamResult: Codable {
    let index: Int
    let expected: Int?
    let measuredAnchors: Int
    let referenceOverlap: Int?
    let detected: Int
    let confidence: Double
    let orange: Bool
    let accurate: Bool
    let verdict: String
}

private struct GroupResult: Codable {
    let group: String
    let frames: Int
    let fixedTop: Int
    let fixedBottom: Int
    let referenceTop: Int?
    let referenceBottom: Int?
    let fixedWarnings: [String]
    let bottomOvershoot: Double?
    let seams: [SeamResult]
    /// 所有截图里都没有完整进入长图的正文锚点
    let lostAnchors: [String]

    var orangeCount: Int { seams.filter(\.orange).count }
    var inaccurate: Int { seams.filter { !$0.accurate && !$0.orange && $0.expected != nil }.count }
    var unknown: Int { seams.filter { $0.expected == nil }.count }
}

private func analyze(_ capture: AcceptanceCapture, source: FileImageSource, output: URL) async throws -> GroupResult {
    let pipeline = StitchPipeline()
    var options = StitchOptions()
    // 对照：SIM_ACCEPTANCE_OVERLAY_BANDS=0 时关闭悬浮栏识别，得到修复前的结果
    options.detectOverlayBands = ProcessInfo.processInfo.environment["SIM_ACCEPTANCE_OVERLAY_BANDS"] != "0"
    let analysis = try await pipeline.analyze(source, options: options)
    let plan = try pipeline.plan(analysis)
    guard let width = capture.frames.first?.pointsWide, width > 0,
          capture.frames.allSatisfy({ abs($0.pointsWide - width) < 0.01 })
    else { throw CocoaError(.fileReadCorruptFile) }
    let scale = analysis.imageSizes[0].width / capture.frames[0].pointsWide
    let native = capture.frames.allSatisfy { $0.contentOrigin != nil }
    let sourceHeight = analysis.imageSizes[0].height
    let referenceTop = native ? Int((capture.frames[0].viewportTop * scale).rounded()) : nil
    let referenceBottom = native ? Int((sourceHeight - capture.frames[0].viewportBottom * scale).rounded()) : nil
    let seams = plan.seams.map { seam in
        let before = capture.frames[seam.index]
        let after = capture.frames[seam.index + 1]
        let (expected, count) = measureDisplacement(before, after, scale: scale, pixelTolerance: pixelTolerance)
        let overlap = expected.map {
            Int(((before.viewportBottom - before.viewportTop) * scale).rounded()) - $0
        }
        let accurate = expected.map { $0 >= 0 && abs($0 - seam.overlap.offset) <= pixelTolerance } ?? false
        let verdict = expected == nil ? "标准答案不足" : seam.isLowConfidence ? "标橙" : accurate ? "准确" : "拼错未标橙"
        return SeamResult(index: seam.index + 1, expected: expected, measuredAnchors: count, referenceOverlap: overlap,
                          detected: seam.overlap.offset, confidence: seam.overlap.confidence,
                          orange: seam.isLowConfidence, accurate: accurate, verdict: verdict)
    }

    var warnings: [String] = []
    if let referenceTop, let referenceBottom, seams.contains(where: { $0.expected.map { $0 != 0 } ?? false }) {
        if abs(referenceTop - analysis.fixedRegions.top) > 12 {
            warnings.append("顶栏与 UIKit 滚动视口边界相差 \(analysis.fixedRegions.top - referenceTop) px")
        }
        if abs(referenceBottom - analysis.fixedRegions.bottom) > 12 {
            warnings.append("底栏与 UIKit 滚动视口边界相差 \(analysis.fixedRegions.bottom - referenceBottom) px")
        }
    }
    // AX 能观测到的正文行如果落在检测的固定栏内，应保留该截图供人工核实。
    // 悬浮栏样本的固定区域包含半透明栏和它下面被透出效果改变的行，这些行里的内容由相邻截图提供，
    // 改用下面「丢内容」检查：每个正文锚点至少在一张截图里完整地进入长图。
    let floating = capture.group.hasPrefix("floating-")
    for (index, frame) in capture.frames.enumerated() where !floating {
        let clipped = frame.anchors.filter { anchor in
            anchor.minY * scale < Double(analysis.fixedRegions.top) - 3 ||
            anchor.maxY * scale > sourceHeight - Double(analysis.fixedRegions.bottom) + 3
        }
        if !clipped.isEmpty {
            warnings.append("第 \(index + 1) 屏有 \(clipped.count) 个正文锚点与检测出的固定栏相交")
        }
    }

    if capture.group.hasPrefix("settings-") || capture.group == "safari-article" {
        // These system apps display iPhone status chrome below the first 12 pt.
        // A segment retaining that edge inside the canvas carries chrome into the result.
        let edge = 12 * scale
        let hasBottomChrome = capture.group == "safari-article" || capture.group == "settings-home"
        for segment in plan.segments {
            if segment.sourceIndex > 0, segment.destinationY > 0, segment.sourceRect.minY < edge,
               segment.sourceRect.maxY > 45 * scale {
                warnings.append("第 \(segment.sourceIndex + 1) 屏的顶部状态栏被带入长图正文")
            }
            if hasBottomChrome, segment.sourceIndex < capture.frames.count - 1,
               segment.sourceRect.maxY > sourceHeight - edge,
               Double(segment.destinationY) + segment.sourceRect.height < plan.canvasSize.height {
                warnings.append("第 \(segment.sourceIndex + 1) 屏的底部工具区被带入长图正文")
            }
        }
    }

    // 丢内容：用独立测得的真实滚动距离把每张截图换算到页面坐标，长图取用的行合在一起，
    // 每个正文锚点（AX 元素）所在的页面行都要被某一张截图提供（拼缝可以从锚点中间穿过）。
    // 真实距离缺失时，后面的截图无法换算，不参与这项检查。
    var origins: [Double?] = [0]
    for seam in seams { origins.append(origins.last!.flatMap { origin in seam.expected.map { origin + Double($0) } }) }
    var pageRows: [ClosedRange<Double>] = []
    for segment in plan.segments {
        guard let origin = origins[segment.sourceIndex] else { continue }
        pageRows.append((origin + Double(segment.sourceRect.minY))...(origin + Double(segment.sourceRect.maxY)))
    }
    pageRows.sort { $0.lowerBound < $1.lowerBound }
    var covered: [ClosedRange<Double>] = []
    for range in pageRows {
        if let previous = covered.last, previous.upperBound >= range.lowerBound - 0.5 {
            covered[covered.count - 1] = previous.lowerBound...max(previous.upperBound, range.upperBound)
        } else {
            covered.append(range)
        }
    }
    var seenKeys: Set<String> = []
    var keptKeys: Set<String> = []
    for (index, frame) in capture.frames.enumerated() {
        guard let origin = origins[index] else { continue }
        for anchor in frame.anchors {
            seenKeys.insert(anchor.key)
            let minY = origin + anchor.minY * scale + Double(pixelTolerance)
            let maxY = origin + anchor.maxY * scale - Double(pixelTolerance)
            if covered.contains(where: { $0.lowerBound <= minY && $0.upperBound >= maxY }) { keptKeys.insert(anchor.key) }
        }
    }
    let lostKeys = seenKeys.subtracting(keptKeys).sorted()

    // 悬浮栏（AX 测得的标签栏 / 导航栏位置）：上一张的底栏、下一张的顶栏都不能夹在长图中间。
    // 第一张的顶栏留在长图最上面，最后一张的底栏留在最下面，沿用固定栏的口径。
    for segment in plan.segments {
        let frame = capture.frames[segment.sourceIndex]
        let endsCanvas = Double(segment.destinationY) + segment.sourceRect.height >= plan.canvasSize.height - 0.5
        for overlay in frame.overlays ?? [] {
            let minY = overlay.minY * scale + Double(pixelTolerance)
            let maxY = overlay.maxY * scale - Double(pixelTolerance)
            guard segment.sourceRect.maxY > minY, segment.sourceRect.minY < maxY else { continue }
            // 最后一张的标签栏下面可能还有它自己的固定底栏，那一段不在画布最末，但同样属于长图末尾
            if overlay.key == "tabBar", !endsCanvas, segment.sourceIndex < capture.frames.count - 1 {
                warnings.append("第 \(segment.sourceIndex + 1) 屏的悬浮标签栏夹在长图中间")
            }
            if overlay.key == "navigationBar", segment.sourceIndex > 0, segment.destinationY > 0 {
                warnings.append("第 \(segment.sourceIndex + 1) 屏的顶部导航栏夹在长图中间")
            }
        }
    }

    let clean = output.appending(path: "\(capture.group)-stitched.png")
    try MappedFileStitchRenderer(scratchDirectory: output).render(plan, source: source, to: clean, format: .png)
    try annotate(plan, clean: clean, seams: seams, to: output.appending(path: "\(capture.group)-preview.png"))

    return GroupResult(group: capture.group, frames: capture.frames.count,
                       fixedTop: analysis.fixedRegions.top, fixedBottom: analysis.fixedRegions.bottom,
                       referenceTop: referenceTop, referenceBottom: referenceBottom, fixedWarnings: warnings,
                       bottomOvershoot: capture.frames.compactMap(\.overshoot).max(), seams: seams,
                       lostAnchors: lostKeys)
}

private func annotate(_ plan: StitchPlan, clean: URL, seams: [SeamResult], to url: URL) throws {
    let thumbnail = try ImageFile.loadThumbnail(clean, maxPixelSize: 12_000)
    let width = thumbnail.width
    let height = thumbnail.height
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { throw StitchError.renderFailed }
    context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: width, height: height))
    let scale = Double(height) / plan.canvasSize.height
    let font = CTFontCreateWithName("Menlo" as CFString, CGFloat(max(13, min(24, width / 25))), nil)
    for (seam, result) in zip(plan.seams, seams) {
        let color: CGColor
        if result.orange {
            color = CGColor(red: 0.89, green: 0.33, blue: 0.03, alpha: 1)
        } else if result.accurate {
            color = CGColor(red: 0, green: 0.39, blue: 0.64, alpha: 1)
        } else {
            color = CGColor(red: 0.67, green: 0.04, blue: 0.12, alpha: 1)
        }
        let y = Double(height) - Double(seam.canvasY) * scale
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: y - 2, width: Double(width), height: 4))
        let status = result.expected == nil ? "NO REFERENCE" : result.orange ? "ORANGE" : result.accurate ? "OK" : "MISS"
        let expected = result.expected.map(String.init) ?? "?"
        let label = "#\(result.index)   \(result.detected) / \(expected) px   \(String(format: "%.2f", result.confidence))  \(status)"
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor.white] as CFDictionary
        guard let text = CFAttributedStringCreate(nil, label as CFString, attributes) else { continue }
        let line = CTLineCreateWithAttributedString(text)
        let badgeY = min(max(y + 2, 0), Double(height) - 32)
        let badgeWidth = CTLineGetTypographicBounds(line, nil, nil, nil) + 18
        context.fill(CGRect(x: 0, y: badgeY, width: badgeWidth, height: 32))
        context.textPosition = CGPoint(x: 8, y: badgeY + 8)
        CTLineDraw(line, context)
    }
    guard let preview = context.makeImage() else { throw StitchError.renderFailed }
    try ImageFile.write(preview, to: url, format: .png)
}

private func run(input: URL, output: URL) async throws -> Int32 {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    var results: [GroupResult] = []
    var failures: [String] = []
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    for (name, minimum) in groups {
        do {
            let data = try Data(contentsOf: input.appending(path: "\(name).json"))
            let capture = try JSONDecoder().decode(AcceptanceCapture.self, from: data)
            if capture.frames.count < minimum {
                failures.append("\(name) 只有 \(capture.frames.count) 帧，要求至少 \(minimum) 帧")
            }
            guard capture.frames.count >= 2 else { continue }
            let source = FileImageSource(capture.frames.map { input.appending(path: $0.image) })
            results.append(try await analyze(capture, source: source, output: output))
        } catch {
            failures.append("\(name) 无法完成分析（\(error)）")
        }
    }

    for result in results where result.group != "bottom-bounce"
        && result.seams.contains(where: { $0.expected.map { $0 <= 0 } ?? false }) {
        failures.append("\(result.group) 包含停止或逆向的截图，滚动帧数不足")
    }
    let shortOverlap = results.first { $0.group == "short-overlap" }?.seams.first?.referenceOverlap
    if !(shortOverlap.map { (1...39).contains($0) } ?? false) { failures.append("短重叠样本应为 1–39 px") }
    let bounce = results.first { $0.group == "bottom-bounce" }
    if bounce?.seams.first?.expected != 0 || !(bounce?.bottomOvershoot.map { $0 > 0 } ?? false) {
        failures.append("回弹样本必须观测到底部越界，并重新停在原来的底部位置")
    }
    try encoder.encode(results).write(to: output.appending(path: "report.json"), options: .atomic)

    var lines = [
        "# M1-V 模拟器拼接验收", "",
        "原始截图与测量清单：\(input.path)", "",
        "标准答案来自 AX 中至少两个相同锚点的实际位移，或测试列表记录的实际 contentOffset。" +
        "偏移容差为 ±\(pixelTolerance) 原图像素。预览蓝线表示准确，橙线表示编辑页会提醒，红线表示遗漏提醒或缺少独立标准答案。", "",
        "| 场景 | 帧数 | 固定顶 / 底栏（px） | 准确 | 标橙 | 拼错未标橙 | 无标准答案 | 固定栏异常 | 丢内容 |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for result in results {
        lines.append("| \(result.group) | \(result.frames) | \(result.fixedTop) / \(result.fixedBottom) | \(result.seams.filter(\.accurate).count) | \(result.orangeCount) | \(result.inaccurate) | \(result.unknown) | \(result.fixedWarnings.count) | \(result.lostAnchors.count) |")
    }
    for result in results {
        lines += ["", "## \(result.group)", "",
                  "[长图](\(result.group)-stitched.png) · [拼缝预览](\(result.group)-preview.png)", ""]
        if let top = result.referenceTop, let bottom = result.referenceBottom {
            lines += ["UIKit 视口独立测得顶／底栏为 \(top) / \(bottom) px。", ""]
        }
        if result.group == "bottom-bounce", let overshoot = result.bottomOvershoot {
            lines += ["实际越过列表底部 \(String(format: "%.2f", overshoot)) pt。两张稳定帧的固定 UI 边界仍列为参考，零位移不用于判定固定栏。", ""]
        }
        lines += result.fixedWarnings.map { "- 固定栏待核对：\($0)" }
        lines += result.lostAnchors.map { "- 没有完整进入长图的正文：\($0)" }
        lines += ["", "| 拼缝 | 标准偏移（px） | 算法偏移（px） | 置信度 | 参考重叠（px） | 匹配锚点 | 结论 |",
                  "| ---: | ---: | ---: | ---: | ---: | ---: | --- |"]
        for seam in result.seams {
            lines.append("| \(seam.index) | \(seam.expected.map(String.init) ?? "—") | \(seam.detected) | \(String(format: "%.4f", seam.confidence)) | \(seam.referenceOverlap.map(String.init) ?? "—") | \(seam.measuredAnchors) | \(seam.verdict) |")
        }
    }
    if !failures.isEmpty { lines += ["", "## 采集或测量缺项", ""] + failures.map { "- \($0)" } }
    let incomplete = !failures.isEmpty || results.contains { $0.unknown > 0 }
    let incorrect = results.contains { $0.inaccurate > 0 || !$0.fixedWarnings.isEmpty || !$0.lostAnchors.isEmpty }
    lines += ["", "结论：\(incomplete ? "存在采集或测量缺项" : incorrect ? "拼接准确性未通过" : "拼接准确性通过")。"]
    try lines.joined(separator: "\n").appending("\n").write(to: output.appending(path: "report.md"), atomically: true, encoding: .utf8)
    print("报告：\(output.appending(path: "report.md").path)")
    return incomplete ? 1 : incorrect ? 2 : 0
}

guard CommandLine.arguments.count == 3 else {
    print("用法：SimAcceptance 原始截图目录 输出目录")
    exit(1)
}
do {
    exit(try await run(input: URL(fileURLWithPath: CommandLine.arguments[1]),
                       output: URL(fileURLWithPath: CommandLine.arguments[2])))
} catch {
    print("生成报告失败：\(error)")
    exit(1)
}
