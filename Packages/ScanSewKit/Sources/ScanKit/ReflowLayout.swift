import CoreGraphics
import Foundation

/// Layout for an upright page crop. All source boxes retain Vision's bottom-left origin.
public struct ReflowLayout: Sendable {
    public enum Kind: String, Sendable {
        case text, illustratedText, image
    }

    public struct Paragraph: Sendable {
        public let text: String
        public let indented: Bool
        public let sourceLineCount: Int
    }

    public enum Block: Sendable, Equatable {
        case runningHeader(String)
        case h1(String)
        case h2(String)
        case byline(String)
        case h3(String)
        case quote(String)
        case listItem(String)
        case paragraph(text: String, indented: Bool)
        case illustration(CGRect)
        case pageNumber(String)
        case sectionHeading(String)
        case table(AIRestoredPage.Block.Table)
        case formula(String)
        case code(String)
    }

    private enum ParagraphRole: Sendable, Equatable {
        case body, label, subtitle, byline, heading, quote, list
    }

    public let kind: Kind
    public let reason: String
    public let title: String?
    public let header: String?
    public let pageNumber: String?
    public let paragraphs: [Paragraph]
    public let photo: CGRect?
    private let opening: [ParagraphRole]
    private let bodyRoles: [ParagraphRole]

    private var restoredBlocks: [Block]? = nil

    static func physicalLines(_ lines: [String]) -> ReflowLayout {
        guard !lines.isEmpty else { return .imagePage(reason: "尚无可用文字行") }
        return .init(kind: .text, reason: "原书逐行复刻", title: nil, header: nil, pageNumber: nil,
                     paragraphs: [], photo: nil, opening: [], bodyRoles: [],
                     restoredBlocks: lines.map { .paragraph(text: $0, indented: false) })
    }

    public static func restored(_ draft: AIRestoredPage) throws -> ReflowLayout {
        _ = try draft.validated()
        let blocks = draft.blocks.compactMap(\.layoutBlock)
        let header = draft.blocks.first(where: { $0.type == .header })?.text
        let number = draft.blocks.first(where: { $0.type == .pageNumber })?.text
        let usesImage = draft.blocks.contains { $0.type == .illustration }
        return .init(kind: usesImage ? .illustratedText : .text, reason: "AI 版面还原",
                     title: draft.blocks.first(where: { $0.type == .h1 })?.text,
                     header: header, pageNumber: number, paragraphs: [], photo: nil,
                     opening: [], bodyRoles: [], restoredBlocks: blocks)
    }

    public var blocks: [Block] {
        if let restoredBlocks { return restoredBlocks }
        var blocks: [Block] = []
        if let header { blocks.append(.runningHeader(header)) }
        func append(_ paragraph: Paragraph, as role: ParagraphRole) {
            switch role {
            case .label, .subtitle: blocks.append(.h2(paragraph.text))
            case .byline: blocks.append(.byline(paragraph.text))
            case .heading: blocks.append(.h3(paragraph.text))
            case .quote: blocks.append(.quote(paragraph.text))
            case .list: blocks.append(.listItem(paragraph.text))
            case .body: blocks.append(.paragraph(text: paragraph.text, indented: paragraph.indented))
            }
        }
        for (paragraph, role) in zip(paragraphs, opening) where role == .label {
            append(paragraph, as: role)
        }
        if let title { blocks.append(.h1(title)) }
        for (paragraph, role) in zip(paragraphs, opening) where role != .label {
            append(paragraph, as: role)
        }
        if let photo { blocks.append(.illustration(photo)) }
        for (paragraph, role) in zip(paragraphs.dropFirst(opening.count), bodyRoles) {
            append(paragraph, as: role)
        }
        if let pageNumber { blocks.append(.pageNumber(pageNumber)) }
        return blocks
    }

    public var plainText: String {
        textRepresentation(markdown: false)
    }

    public var markdown: String {
        kind == .image ? "*原图页*" : textRepresentation(markdown: true)
    }

    private func textRepresentation(markdown: Bool) -> String {
        blocks.compactMap { block -> String? in
            switch block {
            case let .runningHeader(text), let .byline(text), let .listItem(text), let .pageNumber(text): text
            case let .h1(text), let .h2(text): markdown ? "## " + text : text
            case let .sectionHeading(text): markdown ? "## " + text : text
            case let .h3(text): markdown ? "### " + text : text
            case let .quote(text): markdown ? "> " + text : text
            case let .paragraph(text, indented): (indented ? "　　" : "") + text
            case .illustration: markdown ? "*原页照片*" : nil
            case let .table(table):
                ([table.header] + table.rows).map { $0.joined(separator: markdown ? " | " : "\t") }.joined(separator: "\n")
            case let .formula(text), let .code(text): text
            }
        }.joined(separator: "\n\n")
    }

    public static func imagePage(reason: String) -> ReflowLayout {
        .init(kind: .image, reason: reason, title: nil, header: nil, pageNumber: nil,
              paragraphs: [], photo: nil, opening: [], bodyRoles: [])
    }

    /// Applies a conservative single-column rule. Additional columns or uncertain geometry retain the source.
    public static func analyze(lines: [RecognizedText.Line], image: CGImage? = nil) -> ReflowLayout {
        var rows = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        let horizontal = rows.filter { $0.boundingBox.width >= $0.boundingBox.height * 2.5 }
        let height = quantile(horizontal.map { $0.boundingBox.height }, 0.50)
        let width = quantile(horizontal.map { $0.boundingBox.width }, 0.65)
        guard rows.count >= 8, horizontal.count >= 8, height > 0, width >= 0.24 else {
            return imagePage(reason: "横排正文证据不足")
        }

        let wide = horizontal.filter { $0.boundingBox.width >= width * 0.72 }
        // A gently slanted camera crop can shift both margins several glyphs down the page.
        // Inset quotations are still wide enough to be body evidence, but shouldn't tilt the margins.
        let fullWidth = wide.filter { $0.boundingBox.width >= width * 0.90 }
        let slopeRows = fullWidth.count >= 4 ? fullWidth : wide
        let leftSlope = edgeSlope(slopeRows, edge: \.minX)
        let rightSlope = edgeSlope(slopeRows, edge: \.maxX)
        func leftEdge(_ box: CGRect) -> CGFloat { box.minX - leftSlope * (box.midY - 0.5) }
        func rightEdge(_ box: CGRect) -> CGFloat { box.maxX - rightSlope * (box.midY - 0.5) }
        let left = quantile(wide.map { leftEdge($0.boundingBox) }, 0.22)
        let right = quantile(wide.map { rightEdge($0.boundingBox) }, 0.75)
        let center = (left + right) / 2
        let character = quantile(wide.map { row in
            row.boundingBox.width / CGFloat(max(1, row.text.reduce(0) { count, c in
                count + (c.isASCII ? 1.0 : 2.0)
            } / 2))
        }, 0.50)

        var footer: String?
        if let last = rows.last, last.boundingBox.midY < 0.23,
           last.text.range(of: #"^\s*[·•・‧.\-–—]?\s*[0-9]{1,4}\s*[·•・‧.\-–—]?\s*$"#,
                           options: .regularExpression) != nil {
            footer = rows.removeLast().text
        }

        var header: String?
        var title: String?
        var openingText: [Paragraph] = []
        var opening: [ParagraphRole] = []
        func centered(_ box: CGRect) -> Bool { abs(box.midX - center) <= width * 0.16 }
        func takeOpening(_ role: ParagraphRole) {
            openingText.append(.init(text: rows.removeFirst().text, indented: false, sourceLineCount: 1))
            opening.append(role)
        }

        // A standalone roman folio can sit beside a running head, above the body.
        if footer == nil, rows.count > 3, rows[0].boundingBox.midY > 0.81,
           rows[0].boundingBox.width < width * 0.15,
           abs(rows[0].boundingBox.midY - rows[1].boundingBox.midY) < height * 0.8,
           rows[0].text.range(of: #"^[IVXLCDM]{1,6}$"#, options: .regularExpression) != nil {
            footer = rows.removeFirst().text
        }

        if rows.count >= 10 {
            let label = rows[0], headline = rows[1], credit = rows[2]
            let titleGap = headline.boundingBox.midY - credit.boundingBox.midY
            let creditGap = credit.boundingBox.midY - rows[3].boundingBox.midY
            if centered(label.boundingBox), centered(headline.boundingBox),
               label.boundingBox.width < headline.boundingBox.width * 0.65,
               headline.boundingBox.width < width * 0.88,
               label.text.range(of: #"^(推荐序|序言|前言|引言|导读|代序|跋|后记)[一二三四五六七八九十0-9]*$"#,
                                options: .regularExpression) != nil,
               (isByline(credit.text) && titleGap < height * 2.7 && creditGap >= height * 2.5
                || titleGap >= height * 2.5 && headline.boundingBox.height > label.boundingBox.height * 1.18) {
                takeOpening(.label)
                title = rows.removeFirst().text
                if isByline(credit.text) { takeOpening(.byline) }
            }
        }
        if title == nil, rows.count > 2, rows[0].boundingBox.midY > 0.79 {
            let first = rows[0]
            let box = first.boundingBox
            let gap = box.midY - rows[1].boundingBox.midY
            let edgeAligned = abs(box.minX - left) < width * 0.15 || abs(box.maxX - right) < width * 0.15
            if box.width < width * 0.67, gap > height * (edgeAligned ? 2.2 : 2.6),
               box.height < height * (edgeAligned ? 1.28 : 1.12), !isChapter(first.text) {
                header = rows.removeFirst().text
            }
        }
        if title == nil, rows.count > 2 {
            let first = rows[0]
            let box = first.boundingBox
            let gap = box.midY - rows[1].boundingBox.midY
            if centered(box), box.width < width * 0.83,
               isChapter(first.text) || box.height >= height * 1.3 || gap >= height * 2.9 {
                title = rows.removeFirst().text
            }
        }
        if title != nil, rows.count >= 8 {
            let first = rows[0]
            let gap = first.boundingBox.midY - rows[1].boundingBox.midY
            if isByline(first.text), first.boundingBox.width < width * 0.85, gap >= height * 1.65 {
                takeOpening(.byline)
            } else if opening.isEmpty, centered(first.boundingBox), first.boundingBox.width < width * 0.72,
                      first.text.hasPrefix("——"), gap >= height * 1.65 {
                takeOpening(.subtitle)
            }
        }

        guard rows.count >= 7 else { return imagePage(reason: "横排正文证据不足") }
        let aligned = rows.filter { row in
            let box = row.boundingBox
            return box.width >= box.height * 2.5
                && abs(leftEdge(box) - left) <= max(character * 3.2, width * 0.11)
                && rightEdge(box) <= right + width * 0.15
        }
        let rowGaps = zip(rows, rows.dropFirst()).map { $0.boundingBox.midY - $1.boundingBox.midY }
        let pitch = quantile(rowGaps, 0.50)
        let crowded = rowGaps.filter { $0 < max(height * 0.46, pitch * 0.50) }.count
        guard aligned.count * 5 >= rows.count * 4, crowded * 8 <= rows.count,
              pitch > 0, wide.count * 2 >= rows.count else {
            return imagePage(reason: "多栏、竖排或文字行不连续")
        }

        let photo = image.flatMap { topPhoto(in: $0, above: rows[0].boundingBox.maxY,
                                            left: left, right: right) }
        let displacements = rows.map { (leftEdge($0.boundingBox) - left) / max(character, 0.001) }
        let insets = rows.map { (right - rightEdge($0.boundingBox)) / max(character, 0.001) }
        let quoteCandidates = rows.indices.map { index in
            displacements[index] >= 1.2 && insets[index] >= 1.2
                && rows[index].boundingBox.width <= width * 0.90
        }
        let roles: [ParagraphRole] = rows.indices.map { index in
            let line = rows[index]
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if listMarker(in: text) != nil { return .list }
            let gapBefore = index == 0 ? 0 : rowGaps[index - 1]
            let gapAfter = index == rowGaps.count ? 0 : rowGaps[index]
            let isolated = gapBefore >= pitch * 1.28 && gapAfter >= pitch * 1.24
            if text.count <= 28, !text.contains(where: { "。！？；，、.!?;,".contains($0) }),
               line.boundingBox.width < width * 0.72,
               isolated && (line.boundingBox.height >= height * 1.08 || centered(line.boundingBox) || isChapter(text)) {
                return .heading
            }
            if quoteCandidates[index] {
                let neighbors = [index - 1, index + 1].filter(rows.indices.contains)
                let sharesInset = neighbors.contains { other in
                    quoteCandidates[other] && abs(displacements[other] - displacements[index]) < 0.75
                        && rowGaps[min(index, other)] <= pitch * 1.45 && listMarker(in: rows[other].text) == nil
                }
                if sharesInset || (isolated && (text.hasPrefix("“") || text.hasPrefix("「"))) {
                    return .quote
                }
            }
            return .body
        }

        var paragraphs = openingText
        var bodyRoles: [ParagraphRole] = []
        var text = ""
        var count = 0
        var indented = false
        var role = ParagraphRole.body
        func finishParagraph() {
            guard count > 0 else { return }
            paragraphs.append(.init(text: text, indented: indented, sourceLineCount: count))
            bodyRoles.append(role)
            text = ""
            count = 0
        }
        for (index, line) in rows.enumerated() {
            let displacement = displacements[index]
            let hasIndent = (1.30...3.0).contains(displacement)
            let nextRole = roles[index]
            if index > 0 {
                let short = insets[index - 1] > 1.25
                let gap = rowGaps[index - 1]
                let normalBreak = hasIndent && (short || displacement >= 1.65)
                let listContinuation = role == .list && nextRole == .body && !short
                    && gap <= pitch * 1.45
                if gap > pitch * 1.75 || nextRole == .heading || nextRole == .list
                    || role == .heading || (role != nextRole && !listContinuation)
                    || (role == .body && normalBreak) {
                    finishParagraph()
                }
            }
            if count == 0 {
                role = nextRole
                indented = role == .body && hasIndent
            }
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = text.last, let first = trimmed.first,
               last.isASCII, first.isASCII, last.isLetter || last.isNumber, first.isLetter || first.isNumber {
                text.append(" ")
            }
            text += trimmed
            count += 1
        }
        finishParagraph()
        return .init(kind: photo == nil ? .text : .illustratedText, reason: "连续单栏横排",
                     title: title, header: header, pageNumber: footer, paragraphs: paragraphs, photo: photo,
                     opening: opening, bodyRoles: bodyRoles)
    }

    static func listMarker(in text: String) -> Range<String.Index>? {
        text.range(of: #"^\s*(?:[0-9０-９]{1,3}[.．、](?![0-9０-９])|[一二三四五六七八九十百]+、|[•·●▪])\s*(?=\S)"#,
                   options: .regularExpression)
    }

    private static func isByline(_ text: String) -> Bool {
        text.count <= 56 && text.range(
            of: #"^(?:作者|撰文|编译|文|译)[：:]\s*\S|(?:创始人|教授|主编|董事长|研究员|总编辑|CEO)\s*[\p{Han}·]{2,5}$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private static func isChapter(_ text: String) -> Bool {
        text.range(of: #"^\s*第\s*[〇零一二三四五六七八九十百千0-9]+\s*[回章节卷]"#,
                   options: .regularExpression) != nil
    }

    private static func edgeSlope(_ lines: [RecognizedText.Line], edge: KeyPath<CGRect, CGFloat>) -> CGFloat {
        var slopes: [CGFloat] = []
        for (index, line) in lines.enumerated() {
            let first = line.boundingBox
            for next in lines.dropFirst(index + 1) {
                let second = next.boundingBox
                let delta = first.midY - second.midY
                if delta >= 0.22 {
                    slopes.append((first[keyPath: edge] - second[keyPath: edge]) / delta)
                }
            }
        }
        return min(0.22, max(-0.22, quantile(slopes, 0.50)))
    }

    private static func quantile(_ data: [CGFloat], _ fraction: Double) -> CGFloat {
        let sorted = data.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[Int((Double(sorted.count - 1) * fraction).rounded())]
    }

    /// Look for a connected patch of dense colored/dark tiles above the body.
    /// Work on a small raster and use the resulting normalized bounds to crop at original resolution.
    private static func topPhoto(in image: CGImage, above bodyTop: CGFloat, left: CGFloat, right: CGFloat) -> CGRect? {
        guard bodyTop < 0.88, let raster = PageRaster(image, maxLongSide: 256) else { return nil }
        let step = 4
        let columns = raster.width / step
        let rows = raster.height / step
        let xMin = max(1, Int((left - 0.04) * CGFloat(columns)))
        let xMax = min(columns - 1, Int((right + 0.03) * CGFloat(columns)))
        let yMax = min(rows - 1, Int((1 - bodyTop) * CGFloat(rows)))
        guard xMin < xMax, yMax > 2 else { return nil }
        var dense = Set<Int>()
        for y in 1..<yMax {
            for x in xMin..<xMax {
                var hits = 0
                for dy in 0..<step {
                    for dx in 0..<step {
                        let i = ((y * step + dy) * raster.width + x * step + dx) * 4
                        let r = Int(raster.pixels[i]), g = Int(raster.pixels[i + 1]), b = Int(raster.pixels[i + 2])
                        if max(r, g, b) < 135 || (max(r, g, b) - min(r, g, b) > 38 && min(r, g, b) < 190) {
                            hits += 1
                        }
                    }
                }
                if hits >= 7 { dense.insert(y * columns + x) }
            }
        }
        var best: CGRect?
        var largest = 0
        // Row-major seed order also breaks ties between equal-size patches.
        for seed in dense.sorted() where dense.remove(seed) != nil {
            var pending = [seed]
            var component = CGRect.null
            var count = 0
            while let tile = pending.popLast() {
                let x = tile % columns, y = tile / columns
                component = component.union(CGRect(x: x, y: y, width: 1, height: 1))
                count += 1
                for neighbor in [tile - 1, tile + 1, tile - columns, tile + columns] {
                    if dense.remove(neighbor) != nil { pending.append(neighbor) }
                }
            }
            let w = component.width * CGFloat(step) / CGFloat(raster.width)
            let h = component.height * CGFloat(step) / CGFloat(raster.height)
            if w >= 0.12, h >= 0.065, w < 0.78, h < 0.40, count > largest,
               CGFloat(count) > component.width * component.height * 0.38 {
                largest = count
                best = CGRect(x: component.minX * CGFloat(step) / CGFloat(raster.width),
                              y: 1 - component.maxY * CGFloat(step) / CGFloat(raster.height),
                              width: w, height: h)
            }
        }
        return best?.insetBy(dx: -0.008, dy: -0.008).intersection(
            CGRect(x: 0, y: bodyTop, width: 1, height: 1 - bodyTop))
    }
}

extension ReflowLayout {
    var editableText: ReflowText {
        ReflowText(header: header, title: title, paragraphs: paragraphs.map(\.text))
    }

    func replacingText(with text: ReflowText) throws -> ReflowLayout {
        let replacements = [text.header, text.title].compactMap { $0 } + text.paragraphs
        guard (header == nil) == (text.header == nil),
              (title == nil) == (text.title == nil),
              text.paragraphs.count == paragraphs.count,
              replacements.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw ScanError.exportFailed
        }
        return ReflowLayout(kind: kind, reason: reason, title: text.title, header: text.header,
                            pageNumber: pageNumber, paragraphs: zip(paragraphs, text.paragraphs).map { old, new in
            Paragraph(text: new, indented: old.indented, sourceLineCount: old.sourceLineCount)
        }, photo: photo, opening: opening, bodyRoles: bodyRoles)
    }
}
