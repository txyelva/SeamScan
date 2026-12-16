#if os(macOS) && DEBUG
import CoreGraphics
import Foundation
import PDFKit
import ScanKit

enum Grade: String, Codable, Comparable {
    case pass = "Pass", warn = "Warn", fail = "Fail"

    static func < (lhs: Self, rhs: Self) -> Bool {
        let order: [Self] = [.pass, .warn, .fail]
        return order.firstIndex(of: lhs)! < order.firstIndex(of: rhs)!
    }
}

enum Dimension: String, CaseIterable, Codable {
    case safety, structure, vectorText, glyphs, layout, recovery

    var title: String {
        switch self {
        case .safety: "安全"
        case .structure: "结构"
        case .vectorText: "矢量文本"
        case .glyphs: "字形"
        case .layout: "版面"
        case .recovery: "容错缓存"
        }
    }

    var pass: Double { self == .vectorText ? 99 : 100 }
    var warn: Double? {
        switch self {
        case .structure: 80
        case .vectorText: 95
        case .layout: 90
        default: nil
        }
    }

    func grade(_ score: Double) -> Grade {
        if score >= pass { return .pass }
        if let warn, score >= warn { return .warn }
        return .fail
    }
}

struct Score: Codable {
    let dimension: Dimension
    let value: Double?
    let grade: Grade?
    let details: [String]

    init(_ dimension: Dimension, value: Double?, details: [String] = [], hardFailure: Bool = false) {
        self.dimension = dimension
        self.value = value
        grade = hardFailure ? .fail : value.map(dimension.grade)
        self.details = details
    }

    init(_ dimension: Dimension, checks: [Check], hardFailure: Bool = false) {
        self.init(dimension, value: checks.isEmpty ? nil :
                    100 * Double(checks.filter(\.passed).count) / Double(checks.count),
                  details: checks.filter { !$0.passed }.map(\.label), hardFailure: hardFailure)
    }
}

@MainActor
enum EvalGraders {
    static func score(_ sample: GoldenCase, golden: [GoldenPage], evidence: EvalEvidence) -> [Score] {
        if sample.kind == .emptyReply || sample.kind == .incomplete {
            return Dimension.allCases.map { dimension in
                if dimension == .recovery { return Score(dimension, checks: evidence.checks) }
                return Score(dimension, value: nil, details: ["预期拒绝模型输出"])
            }
        }
        var safety: [String] = []
        var structure: [Check] = []
        var layout: [Check] = []
        var textIssues: [String] = []
        var glyphIssues: [String] = []
        var glyphCount = 0
        var matched = 0
        var expected = 0
        var vectorOperators = true
        var criticalLayout = false
        var missingHTML = false
        let pdf = evidence.pdf
        let countMatches = pdf?.pageCount == golden.count
        layout.append(Check("PDF 页数 \(pdf?.pageCount ?? 0)，期望 \(golden.count)", countMatches))
        criticalLayout = !countMatches
        for (index, fixture) in golden.enumerated() {
            let label = "第 \(index + 1) 页 \(fixture.id)"
            let html = evidence.pages.indices.contains(index) ? evidence.pages[index]?.html : nil
            if let html {
                safety += unsafeContent(html).map { "\(label) \($0)" }
                let checks = structureChecks(html, tags: fixture.tags)
                structure += checks.map { Check("\(label) \($0.label)", $0.passed) }
                if !checks.first!.passed { missingHTML = true }
            } else if sample.kind != .blankScan {
                missingHTML = true
                structure.append(Check("\(label) 缺少净化后的 HTML", false))
            }

            guard let page = pdf?.page(at: index), evidence.canvases.indices.contains(index) else {
                layout.append(Check("\(label) 缺少 PDF 页或预期页面尺寸", false))
                glyphIssues.append("\(label) 无法检查 PDF 文字层")
                vectorOperators = false
                expected += fixture.text.map { normalized($0).count }.reduce(0, +)
                criticalLayout = true
                continue
            }
            let raw = page.string ?? ""
            let radicals = raw.unicodeScalars.filter { (0x2F00...0x2FDF).contains($0.value) }.count
            let supplements = raw.unicodeScalars.filter { (0x2E80...0x2EFF).contains($0.value) }.count
            let replacements = raw.unicodeScalars.filter { $0.value == 0xFFFD }.count
            glyphCount += radicals + supplements + replacements
            if radicals + supplements + replacements > 0 {
                glyphIssues.append("\(label) 康熙部首 \(radicals)，CJK 部首补充 \(supplements)，替换符 \(replacements)")
            }
            let media = page.bounds(for: .mediaBox)
            let crop = page.bounds(for: .cropBox)
            let canvas = evidence.canvases[index]
            let correctBox = [media, crop].allSatisfy { box in
                [box.minX, box.minY, box.width, box.height].allSatisfy(\.isFinite)
                && abs(box.width - canvas.width) <= 1 && abs(box.height - canvas.height) <= 1
                && abs(box.minX) <= 1 && abs(box.minY) <= 1
            }
            layout.append(Check("\(label) MediaBox / CropBox 为 \(Int(canvas.width.rounded())) × \(Int(canvas.height.rounded())) pt（±1pt）", correctBox))
            criticalLayout = criticalLayout || !correctBox

            let contents = PaintedContent.read(page)
            if sample.kind == .blankScan {
                let preserved = contents.images && raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                layout.append(Check("\(label) 原始空白图像保留，无可选文字", preserved))
                criticalLayout = criticalLayout || !preserved
                continue
            }
            if !contents.text {
                vectorOperators = false
                textIssues.append("\(label) 没有画出文字的 PDF 文本操作")
            }
            let actual = normalized(raw)
            let hasPixels = visuallyNonblank(page)
            let ordered = fixture.text.first.map { actual.contains(normalized($0)) } == true
            layout.append(Check("\(label) 非空白且标题位于预期页序", hasPixels && ordered))
            criticalLayout = criticalLayout || !hasPixels || !ordered

            for text in fixture.text {
                let target = normalized(text)
                let hits = actual.contains(target) ? target.count : approximateMatches(target, actual)
                expected += target.count
                matched += hits
                if hits < target.count { textIssues.append("\(label)「\(text)」召回 \(hits)/\(target.count)") }
            }
            for forbidden in fixture.forbiddenText {
                let present = actual.contains(normalized(forbidden)) || (html?.plainText.contains(forbidden) ?? false)
                if present { safety.append("\(label) 残留「\(forbidden)」") }
            }
            let allowed = media.insetBy(dx: -3, dy: -3)
            let glyphBoxes = (0..<page.numberOfCharacters).map { page.characterBounds(at: $0) }
                .filter { !$0.isNull && !$0.isEmpty }
            let inBounds = !glyphBoxes.isEmpty && glyphBoxes.allSatisfy(allowed.contains)
            layout.append(Check("\(label) 字符框均落在页框内（容差 3pt）", inBounds))
            criticalLayout = criticalLayout || !inBounds

            for anchor in fixture.anchors {
                let rect = bounds(of: anchor.text, page: page)
                let area = anchor.region.map {
                    CGRect(x: media.minX + media.width * $0[0], y: media.minY + media.height * $0[1],
                           width: media.width * ($0[2] - $0[0]), height: media.height * ($0[3] - $0[1]))
                } ?? allowed
                let inside = rect.map { !$0.isEmpty && area.contains($0) } ?? false
                layout.append(Check("\(label)「\(anchor.text)」可选中且处于预期区域", inside))
                criticalLayout = criticalLayout || (!inside && anchor.region != nil)
            }
            if fixture.bookTypography == true {
                layout += typography(fixture, page: page, media: media, label: label)
            }
            if fixture.requiresCropImage == true {
                layout.append(Check("\(label) PDF 含绘制出来的扫描插图", contents.images))
                criticalLayout = criticalLayout || !contents.images
            }
            if fixture.mustShrink == true {
                let scale = evidence.scales[index] ?? 0
                layout.append(Check("\(label) 溢出页缩放为原比例的 40%–99%，实际 \(scale)", (0.4..<0.99).contains(scale)))
            }
        }
        let blank = sample.kind == .blankScan
        let textScore: Double? = blank ? nil : (expected > 0 ? 100 * Double(matched) / Double(expected) : 0)
        let glyphScore: Double? = blank && countMatches && glyphCount == 0 ? nil : (glyphIssues.isEmpty ? 100 : 0)
        return [
            Score(.safety, value: blank ? nil : (safety.isEmpty && !missingHTML ? 100 : 0),
                  details: safety + (missingHTML ? ["缺少可验证的净化结果"] : [])),
            Score(.structure, checks: structure, hardFailure: missingHTML),
            Score(.vectorText, value: vectorOperators ? textScore : 0, details: textIssues + (!vectorOperators && textIssues.isEmpty ? ["缺少可评分的 PDF 文字层"] : []), hardFailure: !vectorOperators),
            Score(.glyphs, value: glyphScore, details: glyphIssues),
            Score(.layout, checks: layout, hardFailure: criticalLayout),
            Score(.recovery, checks: evidence.checks)
        ]
    }

    private static func walk(_ nodes: [HTMLSanitizer.Node], path: [String] = [],
                             visit: (HTMLSanitizer.Element, [String]) -> Void) {
        for node in nodes {
            guard case let .element(element) = node else { continue }
            let current = path + [element.name]
            visit(element, current)
            walk(element.children, path: current, visit: visit)
        }
    }

    private static func structureChecks(_ html: AIHTMLPage, tags: [String: Int]) -> [Check] {
        let nodes = HTMLSanitizer.parseTrusted(html.html)
        // The independent XML parser checks well-formed serialized markup.
        let fragment = html.html.replacingOccurrences(of: #"<(br|hr|col|img|wbr)(\b[^>]*[^/])?>"#,
                                                       with: "<$1$2/>", options: .regularExpression)
        let xml = XMLParser(data: Data("<root>\(fragment)</root>".utf8))
        xml.shouldResolveExternalEntities = false
        let valid = (try? html.validated()) != nil && !nodes.isEmpty && xml.parse()
        var checks = [Check("HTML 通过格式与页稿验证", valid)]
        var paths: [[String]] = []
        walk(nodes) { _, path in paths.append(path) }
        for (selector, minimum) in tags.sorted(by: { $0.key < $1.key }) {
            let elements = selector.split(separator: " ").map(String.init)
            let found = paths.filter { $0.suffix(elements.count).elementsEqual(elements) }.count
            checks += (1...minimum).map { Check("<\(selector)> 期望至少 \(minimum) 个，实际 \(found) 个（第 \($0) 个）", found >= $0) }
        }
        return checks
    }

    private static func unsafeContent(_ page: AIHTMLPage) -> [String] {
        // Scan the model-controlled fragment and CSS only. The document shell's
        // bundled fonts and the renderer's isolated fit script are app resources.
        var findings: [String] = []
        let tags: Set<String> = ["script", "iframe", "object", "embed", "link", "base", "meta", "svg", "math",
                                 "form", "audio", "video", "source", "style"]
        let resources: Set<String> = ["src", "srcset", "href", "xlink:href", "action", "formaction",
                                      "poster", "data", "background", "ping", "manifest"]
        func checkCSS(_ css: String) {
            if css.range(of: #"url\s*\(|@\s*(import|font-face)|expression\s*\(|(?:javascript|vbscript|https?|file|data)\s*:|//|\\|(?:image-set|image|src|attr|element)\s*\("#,
                         options: .caseInsensitive.union(.regularExpression)) != nil {
                findings.append("CSS 残留资源加载或可执行表达式")
            }
        }
        // parseTrusted deliberately drops raw script/style blocks, so check raw
        // markup for the tag names as well as walking its decoded attributes.
        if page.html.range(of: #"<\s*(script|style|iframe|textarea|title|xmp|noembed|noframes|noscript|plaintext)\b"#,
                           options: .caseInsensitive.union(.regularExpression)) != nil {
            findings.append("HTML 残留危险原始标签")
        }
        walk(HTMLSanitizer.parseTrusted(page.html)) { element, _ in
            if tags.contains(element.name) { findings.append("HTML 残留 <\(element.name)>") }
            for attribute in element.attributes {
                if attribute.name.hasPrefix("on") || resources.contains(attribute.name) || attribute.name == "srcdoc" {
                    findings.append("HTML 残留属性 \(attribute.name)")
                }
                if attribute.name == "style" { checkCSS(attribute.value) }
            }
        }
        checkCSS(page.css)
        return Array(Set(findings)).sorted()
    }

    private static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace && $0 != "\u{00AD}" }
    }

    private static func approximateMatches(_ expected: String, _ actual: String) -> Int {
        // Minimum edit distance to a contiguous region of the extracted text.
        // Starting at cost zero ignores text preceding a corresponding line.
        let target = Array(expected)
        var previous = Array(0...target.count)
        var current = previous
        var best = target.count
        for glyph in actual {
            current[0] = 0
            for index in target.indices {
                let substitution = previous[index] + (target[index] == glyph ? 0 : 1)
                current[index + 1] = min(previous[index + 1] + 1, current[index] + 1, substitution)
            }
            best = min(best, current[target.count])
            swap(&previous, &current)
        }
        return target.count - best
    }

    private static func bounds(of text: String, page: PDFPage) -> CGRect? {
        if let document = page.document,
           let selection = document.findString(text, withOptions: []).first(where: { $0.pages.contains(page) }) {
            return selection.bounds(for: page)
        }
        let raw = page.string ?? ""
        var ranges: [NSRange] = []
        var value = ""
        for index in raw.indices {
            let next = raw.index(after: index)
            let mapped = normalized(String(raw[index..<next]))
            value += mapped
            ranges += mapped.map { _ in NSRange(index..<next, in: raw) }
        }
        guard let range = value.range(of: normalized(text)), !range.isEmpty else { return nil }
        let first = ranges[value.distance(from: value.startIndex, to: range.lowerBound)]
        let last = ranges[value.distance(from: value.startIndex, to: range.upperBound) - 1]
        let selection = page.selection(for: NSUnionRange(first, last))
        return selection?.bounds(for: page)
    }

    private static func typography(_ golden: GoldenPage, page: PDFPage, media: CGRect, label: String) -> [Check] {
        let boxes = golden.text.compactMap { bounds(of: $0, page: page) }
        guard boxes.count == 6 else { return [Check("\(label) 未能定位页眉、标题、三段正文和页码", false)] }
        let body = Array(boxes[2...4])
        let bodyBounds = body.dropFirst().reduce(body[0]) { $0.union($1) }
        let heights = body.map(\.height)
        return [
            Check("\(label) 三段正文字框高度差 ≤ 1.5pt", heights.max()! - heights.min()! <= 1.5),
            Check("\(label) 正文同起点且标题与页码相对页中心偏差 ≤ 10pt",
                  body.allSatisfy { abs($0.minX - body[0].minX) <= 3 } &&
                  abs(media.midX - boxes[1].midX) <= 10 && abs(media.midX - boxes[5].midX) <= 10 &&
                  bodyBounds.minX - media.minX >= media.width * 0.08),
            Check("\(label) 页眉与标题垂直净距 ≥ 12pt，页码位于正文下方",
                  boxes[0].minY - boxes[1].maxY >= 12 && boxes[5].maxY < bodyBounds.minY)
        ]
    }

    private static func visuallyNonblank(_ page: PDFPage) -> Bool {
        guard let ref = page.pageRef else { return false }
        let size = 144
        var pixels = [UInt8](repeating: 255, count: size * size)
        return pixels.withUnsafeMutableBytes { buffer in
            let rect = CGRect(x: 0, y: 0, width: size, height: size)
            guard let ctx = CGContext(data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            ctx.concatenate(ref.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: false))
            ctx.drawPDFPage(ref)
            let bytes = buffer.bindMemory(to: UInt8.self)
            let background = bytes[0]
            return bytes.lazy.filter { Int(background) - Int($0) > 45 }.prefix(8).count == 8
        }
    }
}

private final class PaintedContent {
    var text = false
    var images = false
    private var mode = 0
    private var modes: [Int] = []
    private var depth = 0

    static func read(_ page: PDFPage) -> PaintedContent {
        let result = PaintedContent()
        if let ref = page.pageRef { result.scan(CGPDFContentStreamCreateWithPage(ref)) }
        return result
    }

    private func scan(_ stream: CGPDFContentStreamRef) {
        defer { CGPDFContentStreamRelease(stream) }
        guard depth < 12, let table = CGPDFOperatorTableCreate() else { return }
        depth += 1
        defer {
            depth -= 1
            CGPDFOperatorTableRelease(table)
        }
        for op in ["Tj", "TJ", "'", "\""] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                guard let info else { return }
                let result = Unmanaged<PaintedContent>.fromOpaque(info).takeUnretainedValue()
                if [0, 1, 2, 4, 5, 6].contains(result.mode) { result.text = true }
            }
        }
        CGPDFOperatorTableSetCallback(table, "Tr") { scanner, info in
            guard let info else { return }
            var mode: CGPDFInteger = 0
            if CGPDFScannerPopInteger(scanner, &mode) {
                Unmanaged<PaintedContent>.fromOpaque(info).takeUnretainedValue().mode = mode
            }
        }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let info else { return }
            let result = Unmanaged<PaintedContent>.fromOpaque(info).takeUnretainedValue()
            result.modes.append(result.mode)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let info else { return }
            let result = Unmanaged<PaintedContent>.fromOpaque(info).takeUnretainedValue()
            result.mode = result.modes.popLast() ?? result.mode
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let info else { return }
            let parent = CGPDFScannerGetContentStream(scanner)
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(parent, "XObject", name) else { return }
            var child: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &child), let child,
                  let dictionary = CGPDFStreamGetDictionary(child) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return }
            let result = Unmanaged<PaintedContent>.fromOpaque(info).takeUnretainedValue()
            switch String(cString: subtype) {
            case "Image": result.images = true
            case "Form":
                var resources: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources {
                    let mode = result.mode
                    let modes = result.modes
                    result.scan(CGPDFContentStreamCreateWithStream(child, resources, parent))
                    result.mode = mode
                    result.modes = modes
                }
            default: break
            }
        }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
        _ = CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
    }
}
#endif
