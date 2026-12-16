import CoreGraphics
import CoreText
import Darwin
import Foundation

public enum ReflowPDFExporter {
    /// 130 × 185 mm, a commonly used 32mo book trim.
    public static let pageSize = CGSize(width: 130 * 72 / 25.4, height: 185 * 72 / 25.4)

    public struct Page {
        public let image: CGImage
        public let layout: ReflowLayout

        public init(image: CGImage, layout: ReflowLayout) {
            self.image = image
            self.layout = layout
        }
    }

    /// Reads one source at a time. The returned 1-based PDF ranges include any overflow sheets.
    /// The caller owns the source images and can continue using them after export.
    @discardableResult
    public static func write(to destination: URL, pageCount: Int, style: ReflowStyle = .standard,
                             pageAt: (Int) throws -> Page) throws -> [ClosedRange<Int>] {
        try writeLayouts(to: destination, pageCount: pageCount, style: style) { index in
            let page = try pageAt(index)
            return (page.layout, page.image)
        }
    }

    static func writeLayouts(to destination: URL, pageCount: Int, style: ReflowStyle,
                             pageAt: (Int) throws -> (ReflowLayout, CGImage?)) throws -> [ClosedRange<Int>] {
        guard pageCount > 0 else { throw ScanError.exportFailed }
        // Write to a sibling so a failed page or interrupted export leaves the previous PDF intact.
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".reflow-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: temp) }
        var paper = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(url: temp as CFURL),
              let pdf = CGContext(consumer: consumer, mediaBox: &paper, nil) else { throw ScanError.exportFailed }
        let renderer = Renderer(context: pdf, paper: paper, style: style)
        var ranges: [ClosedRange<Int>] = []
        var first = 1
        for index in 0..<pageCount {
            try Task.checkCancellation()
            let next = try autoreleasepool {
                let (layout, image) = try pageAt(index)
                let count = try renderer.draw(layout, image: image, sourceNumber: index + 1)
                return first + count
            }
            ranges.append(first...(next - 1))
            first = next
        }
        pdf.closePDF()
        try Task.checkCancellation()
        try temp.withUnsafeFileSystemRepresentation { source in
            try destination.withUnsafeFileSystemRepresentation { target in
                guard let source, let target else { throw ScanError.exportFailed }
                if rename(source, target) != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
        return ranges
    }

    private struct Renderer {
        let context: CGContext
        let paper: CGRect
        let style: ReflowStyle
        let margin: CGFloat = 34
        let bottom: CGFloat = 56
        let ink = color(0x22201E)
        let headline = color(0x141414)
        let quiet = color(0x7A7670)
        let rule = color(0xD7D0C4)

        private var bodySize: CGFloat { style.textSize.points }
        private var contentWidth: CGFloat { paper.width - 2 * margin }

        func draw(_ layout: ReflowLayout, image: CGImage?, sourceNumber: Int) throws -> Int {
            if layout.kind == .image {
                guard let source = image else { throw ScanError.exportFailed }
                context.beginPDFPage(nil)
                drawImage(source, in: paper.insetBy(dx: 12, dy: 12))
                context.endPDFPage()
                return 1
            }
            var sheets = 0
            var top: CGFloat = 0
            let number = layout.pageNumber ?? "· \(sourceNumber) ·"

            func beginSheet() {
                sheets += 1
                context.beginPDFPage(nil)
                context.setFillColor(style.paper == .warm ? Self.color(0xFAF7F0) : Self.color(0xFFFFFF))
                context.fill(paper)
                if let header = layout.header {
                    furniture(header, baseline: paper.height - 29)
                    stroke(from: CGPoint(x: margin, y: paper.height - 36),
                           to: CGPoint(x: paper.width - margin, y: paper.height - 36))
                }
                top = paper.height - 59
            }
            func finishSheet() {
                furniture(sheets == 1 ? number : "\(number)  /  \(sheets)", baseline: 28)
                context.endPDFPage()
            }
            func reserve(_ height: CGFloat) {
                if top - height < bottom {
                    finishSheet()
                    beginSheet()
                }
            }

            beginSheet()
            defer { finishSheet() }
            for block in layout.blocks {
                try Task.checkCancellation()
                let text: String
                let format: TextFormat
                switch block {
                case .runningHeader, .pageNumber:
                    continue
                case let .illustration(crop):
                    guard let source = image else { throw ScanError.exportFailed }
                    let image = try cropped(source, to: crop)
                    let scale = min(contentWidth * 0.76 / CGFloat(image.width), 124 / CGFloat(image.height))
                    let height = CGFloat(image.height) * scale
                    let width = CGFloat(image.width) * scale
                    reserve(height + 24)
                    top -= 8
                    let anchor = min(1, max(0, (crop.midX - 0.30) / 0.40))
                    let rect = CGRect(x: margin + anchor * (contentWidth - width), y: top - height,
                                      width: width, height: height)
                    drawImage(image, in: rect)
                    context.setStrokeColor(rule)
                    context.setLineWidth(0.5)
                    context.stroke(rect.insetBy(dx: -0.5, dy: -0.5))
                    top -= height + 16
                    continue
                case let .table(table):
                    try drawTable(table, top: { top }, reserve: reserve, advance: { top -= $0 })
                    continue
                case let .sectionHeading(value):
                    text = value
                    format = .init(size: bodySize + 3, color: headline, bold: true,
                                   leading: 1.44, before: 8, after: 4, keepWithNext: true)
                case let .formula(value):
                    text = value
                    format = .init(size: bodySize, color: ink, alignment: .center, before: 4)
                case let .code(value):
                    text = value
                    format = .init(size: bodySize * 0.9, color: ink, inset: 8, monospace: true)
                case let .h1(value):
                    text = value
                    format = .init(size: bodySize + 7, color: headline, bold: true, alignment: .center,
                                   leading: 1.34, before: 8, after: 9)
                case let .h2(value):
                    text = value
                    format = .init(size: bodySize * 0.88, color: quiet, bold: true, alignment: .center,
                                   leading: 1.45, before: 6, after: 2)
                case let .byline(value):
                    text = value
                    format = .init(size: bodySize * 0.88, color: quiet, alignment: .center,
                                   leading: 1.45, before: 2, after: 25)
                case let .h3(value):
                    text = value
                    format = .init(size: bodySize + 1, color: headline, bold: true,
                                   leading: 1.48, before: 9, after: 5, keepWithNext: true)
                case let .quote(value):
                    text = value
                    format = .init(size: bodySize, color: Self.color(0x57514B), inset: 17, quote: true)
                case let .listItem(value):
                    text = value
                    format = .init(size: bodySize, color: ink, list: true)
                case let .paragraph(value, indented):
                    text = value
                    format = .init(size: bodySize, color: ink, firstIndent: indented ? 2 * bodySize : 0)
                }

                let attributed = attributedText(text, format: format)
                let typesetter = CTTypesetterCreateWithAttributedString(attributed)
                let pitch = format.size * format.leading
                let markerWidth = listIndent(text, format: format)
                reserve(format.before + pitch + (format.keepWithNext ? pitch + format.after : 0))
                top -= format.before
                var offset = 0
                while offset < attributed.length {
                    try Task.checkCancellation()
                    let indent = format.inset + (offset == 0 ? format.firstIndent : markerWidth)
                    let width = contentWidth - indent - format.inset
                    var length = CTTypesetterSuggestLineBreak(typesetter, offset, Double(width))
                    if length == 0 { length = CTTypesetterSuggestClusterBreak(typesetter, offset, Double(width)) }
                    guard length > 0 else { throw ScanError.exportFailed }
                    var line = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: length))
                    var ascent: CGFloat = 0, descent: CGFloat = 0
                    let measured = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                    let lineHeight = max(pitch, ascent + descent + 1)
                    reserve(lineHeight)
                    let baseline = top - (lineHeight - ascent - descent) / 2 - ascent
                    let centerOffset = format.alignment == .center ? max(0, width - measured) / 2 : 0
                    if format.alignment == .natural, offset + length < attributed.length, measured > width * 0.94,
                       let justified = CTLineCreateJustifiedLine(line, 1, Double(width)) {
                        line = justified
                    }
                    if format.quote {
                        let x = margin + format.inset - 9
                        stroke(from: CGPoint(x: x, y: top),
                               to: CGPoint(x: x, y: top - lineHeight - 0.1))
                    }
                    drawLine(line, x: margin + indent + centerOffset, baseline: baseline)
                    top -= lineHeight
                    offset += length
                }
                top -= format.after
            }
            return sheets
        }

        private func drawTable(_ table: AIRestoredPage.Block.Table, top: () -> CGFloat,
                               reserve: (CGFloat) -> Void, advance: (CGFloat) -> Void) throws {
            let rows = [table.header] + table.rows
            let columns = table.header.count
            let size = min(bodySize * 0.84, contentWidth / CGFloat(columns) - 4)
            let padding: CGFloat = 2
            let pitch = size * 1.55
            let body = TextFormat(size: size, color: ink)
            let header = TextFormat(size: size, color: headline, bold: true)
            let minimum = min(53, contentWidth / CGFloat(columns) * 0.72)
            var weights = Array(repeating: CGFloat(1), count: columns)
            // Long cells wrap. Capping weights prevents a single long cell from squeezing its neighbors.
            for (index, row) in rows.enumerated() {
                try Task.checkCancellation()
                for (column, cell) in row.enumerated() {
                    let sample = String(cell.prefix(48))
                    let line = CTLineCreateWithAttributedString(attributedText(sample, format: index == 0 ? header : body))
                    weights[column] = max(weights[column], min(145, CTLineGetTypographicBounds(line, nil, nil, nil) + 4))
                }
            }
            let remaining = contentWidth - minimum * CGFloat(columns)
            let totalWeight = weights.reduce(0, +)
            let widths = weights.map { minimum + remaining * $0 / totalWeight }
            advance(5)
            for (index, row) in rows.enumerated() {
                try Task.checkCancellation()
                let lines = try zip(row, widths).map { cell, width in
                    try cellLines(cell, width: width - 2 * padding, format: index == 0 ? header : body)
                }
                for lineIndex in 0..<(lines.map(\.count).max() ?? 1) {
                    try Task.checkCancellation()
                    let height = pitch + (lineIndex == 0 ? 2 : 0)
                    reserve(height)
                    let y = top()
                    var x = margin
                    for (column, width) in widths.enumerated() {
                        let rect = CGRect(x: x, y: y - height, width: width, height: height)
                        if index == 0 {
                            context.setFillColor(Self.color(style.paper == .warm ? 0xF0EADF : 0xF1F1F1))
                            context.fill(rect)
                        }
                        stroke(from: CGPoint(x: x, y: y), to: CGPoint(x: x, y: y - height))
                        if lineIndex == 0 {
                            stroke(from: CGPoint(x: x, y: y), to: CGPoint(x: x + width, y: y))
                        }
                        // Keep a visible boundary on a continuation sheet and at the end of the table.
                        stroke(from: CGPoint(x: x, y: y - height), to: CGPoint(x: x + width, y: y - height))
                        if lines[column].indices.contains(lineIndex) {
                            context.saveGState()
                            context.clip(to: rect)
                            drawLine(lines[column][lineIndex], x: x + padding, baseline: y - size - 1)
                            context.restoreGState()
                        }
                        x += width
                    }
                    stroke(from: CGPoint(x: x, y: y), to: CGPoint(x: x, y: y - height))
                    advance(height)
                }
            }
            advance(8)
        }

        private func cellLines(_ text: String, width: CGFloat, format: TextFormat) throws -> [CTLine] {
            let value = attributedText(text.isEmpty ? " " : text, format: format)
            let typesetter = CTTypesetterCreateWithAttributedString(value)
            var lines: [CTLine] = []
            var offset = 0
            while offset < value.length {
                try Task.checkCancellation()
                var length = CTTypesetterSuggestLineBreak(typesetter, offset, Double(width))
                if length == 0 { length = CTTypesetterSuggestClusterBreak(typesetter, offset, Double(width)) }
                // An unusually wide glyph may exceed even the smallest column. Consume one composed character.
                if length == 0 { length = (value.string as NSString).rangeOfComposedCharacterSequence(at: offset).length }
                lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: length)))
                offset += length
            }
            return lines
        }

        private func cropped(_ image: CGImage, to box: CGRect) throws -> CGImage {
            let w = CGFloat(image.width), h = CGFloat(image.height)
            let crop = CGRect(x: box.minX * w, y: (1 - box.maxY) * h,
                              width: box.width * w, height: box.height * h).integral
            guard let result = image.cropping(to: crop) else { throw ScanError.exportFailed }
            return result
        }

        private func drawImage(_ image: CGImage, in box: CGRect) {
            let scale = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2,
                                          width: size.width, height: size.height))
        }

        private func furniture(_ text: String, baseline: CGFloat) {
            var format = TextFormat(size: 8, color: quiet)
            var line = CTLineCreateWithAttributedString(attributedText(text, format: format))
            var width = CTLineGetTypographicBounds(line, nil, nil, nil)
            if width > contentWidth {
                format.size *= contentWidth / width * 0.98
                line = CTLineCreateWithAttributedString(attributedText(text, format: format))
                width = CTLineGetTypographicBounds(line, nil, nil, nil)
            }
            drawLine(line, x: (paper.width - width) / 2, baseline: baseline)
        }

        private func listIndent(_ text: String, format: TextFormat) -> CGFloat {
            guard format.list, let marker = ReflowLayout.listMarker(in: text) else { return 0 }
            let line = CTLineCreateWithAttributedString(attributedText(String(text[marker]), format: format))
            return CTLineGetTypographicBounds(line, nil, nil, nil)
        }

        private func attributedText(_ text: String, format: TextFormat) -> NSAttributedString {
            let attributed = NSMutableAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): format.monospace
                    ? CTFontCreateWithName("Menlo-Regular" as CFString, format.size, nil)
                    : font(format.size, bold: format.bold),
                NSAttributedString.Key(kCTLanguageAttributeName as String): "zh-Hans",
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): format.color
            ])
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            Self.mixedScript.enumerateMatches(in: text, range: range) { match, _, _ in
                if let match {
                    attributed.addAttribute(NSAttributedString.Key(kCTKernAttributeName as String),
                                            value: format.size * 0.085, range: match.range)
                }
            }
            return attributed
        }

        // Kern at script boundaries instead of inserting space characters into selectable text.
        private static let mixedScript = try! NSRegularExpression(
            pattern: #"[\p{Han}](?=[A-Za-z0-9])|[A-Za-z0-9](?=\p{Han})"#
        )

        private func stroke(from: CGPoint, to: CGPoint) {
            context.setStrokeColor(rule)
            context.setLineWidth(0.5)
            context.move(to: from)
            context.addLine(to: to)
            context.strokePath()
        }

        private func drawLine(_ line: CTLine, x: CGFloat, baseline: CGFloat) {
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(line, context)
        }

        private func font(_ size: CGFloat, bold: Bool) -> CTFont {
            // Some iOS installations only have the system Mincho face available offline.
            // Core Text fills its missing simplified glyphs using the zh-Hans cascade.
            let serif = bold
                ? ["STSongti-SC-Bold", "SongtiSC-Bold", "STSongti-SC-Regular", "STSong", "HiraMinProN-W6"]
                : ["STSongti-SC-Regular", "SongtiSC-Regular", "STSong", "HiraMinProN-W3"]
            let sans = bold ? ["PingFangSC-Semibold", "HiraginoSans-W6"]
                            : ["PingFangSC-Regular", "HiraginoSans-W3"]
            for name in style.paper == .modern ? sans : serif + sans {
                let font = CTFontCreateWithName(name as CFString, size, nil)
                if CTFontCopyPostScriptName(font) as String == name { return font }
            }
            return CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, "zh-Hans" as CFString)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        }

        private static func color(_ hex: UInt32) -> CGColor {
            CGColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }

    private struct TextFormat {
        var size: CGFloat
        var color: CGColor
        var bold = false
        var alignment: CTTextAlignment = .natural
        var leading: CGFloat = 1.62
        var before: CGFloat = 0
        var after: CGFloat = 7
        var firstIndent: CGFloat = 0
        var inset: CGFloat = 0
        var quote = false
        var list = false
        var keepWithNext = false
        var monospace = false
    }
}
