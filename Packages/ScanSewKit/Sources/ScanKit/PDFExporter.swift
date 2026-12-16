import CoreGraphics
import CoreText
import Foundation

/// 导出时每一页需要的数据。
public struct ExportPage: Sendable {
    public var image: CGImage
    public var text: RecognizedText?

    public init(image: CGImage, text: RecognizedText? = nil) {
        self.image = image
        self.text = text
    }
}

public enum PageSize: String, CaseIterable, Codable, Sendable {
    /// 页面大小跟随图片比例（默认，不留白）
    case fitImage
    case a4
    case letter

    fileprivate func bounds(for image: CGImage) -> CGRect {
        switch self {
        case .fitImage: CGRect(x: 0, y: 0, width: image.width, height: image.height)
        case .a4: CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        case .letter: CGRect(x: 0, y: 0, width: 612, height: 792)
        }
    }
}

/// 导出扫描文档。
public protocol DocumentExporting: Sendable {
    /// 按需加载页面。文字层使用 OCR 坐标，供 PDF 搜索和选择。
    func exportPDF(
        pageCount: Int, pageSize: PageSize, includeTextLayer: Bool, to url: URL,
        loadPage: (Int) throws -> ExportPage
    ) throws
    func exportText(pageTexts: [String?], to url: URL) throws
}

public extension DocumentExporting {
    func exportPDF(pages: [ExportPage], pageSize: PageSize, includeTextLayer: Bool, to url: URL) throws {
        try exportPDF(pageCount: pages.count, pageSize: pageSize, includeTextLayer: includeTextLayer, to: url) { pages[$0] }
    }

    func exportText(pages: [ExportPage], to url: URL) throws {
        try exportText(pageTexts: pages.map { $0.text?.plainText }, to: url)
    }
}

public struct PDFKitExporter: DocumentExporting {
    public init() {}

    public func exportPDF(
        pageCount: Int, pageSize: PageSize, includeTextLayer: Bool, to url: URL,
        loadPage: (Int) throws -> ExportPage
    ) throws {
        guard pageCount > 0 else { throw ScanError.exportFailed }

        let files = FileManager.default
        let temporary = url.deletingLastPathComponent().appending(path: ".\(UUID()).pdf")
        defer { try? files.removeItem(at: temporary) }
        guard let pdf = CGContext(temporary as CFURL, mediaBox: nil, nil) else {
            throw ScanError.exportFailed
        }

        do {
            defer { pdf.closePDF() }
            for index in 0..<pageCount {
                try Task.checkCancellation()
                try autoreleasepool {
                    let page = try loadPage(index)
                    var bounds = pageSize.bounds(for: page.image)
                    let mediaBox = withUnsafeBytes(of: &bounds) { Data($0) }
                    let pageInfo = [kCGPDFContextMediaBox as String: mediaBox]
                    pdf.beginPDFPage(pageInfo as CFDictionary)
                    let width = CGFloat(page.image.width)
                    let height = CGFloat(page.image.height)
                    let scale = min(bounds.width / width, bounds.height / height)
                    let frame = CGRect(x: (bounds.width - width * scale) / 2, y: (bounds.height - height * scale) / 2,
                                       width: width * scale, height: height * scale)
                    pdf.draw(page.image, in: frame)
                    if includeTextLayer, let text = page.text {
                        for line in text.lines { draw(line, in: frame, on: pdf) }
                    }
                    pdf.endPDFPage()
                }
            }
        }
        if files.fileExists(atPath: url.path) {
            _ = try files.replaceItemAt(url, withItemAt: temporary)
        } else {
            try files.moveItem(at: temporary, to: url)
        }
    }

    private func draw(_ recognizedLine: RecognizedText.Line, in imageFrame: CGRect, on pdf: CGContext) {
        let box = recognizedLine.boundingBox.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !recognizedLine.text.isEmpty, !box.isEmpty else { return }
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let attributed = NSAttributedString(string: recognizedLine.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        guard width > 0, ascent + descent > 0 else { return }
        let positioned = positionedLine(attributed, line: line, width: width, box: box, text: recognizedLine)

        pdf.saveGState()
        pdf.translateBy(x: imageFrame.minX + box.minX * imageFrame.width,
                        y: imageFrame.minY + box.minY * imageFrame.height)
        pdf.scaleBy(x: box.width * imageFrame.width / width,
                    y: box.height * imageFrame.height / (ascent + descent))
        pdf.textMatrix = .identity
        pdf.textPosition = CGPoint(x: positioned.offset, y: descent)
        pdf.setTextDrawingMode(.invisible)
        CTLineDraw(positioned.line, pdf)
        pdf.restoreGState()
    }

    /// Keep one searchable text run, with spacing guided by the source glyphs.
    /// Text without usable per-character bounds keeps the existing line layout.
    private func positionedLine(_ attributed: NSAttributedString, line: CTLine, width: CGFloat, box: CGRect,
                                text: RecognizedText.Line) -> (line: CTLine, offset: CGFloat) {
        guard let bounds = text.characterBounds, bounds.count > 1, bounds.count == text.text.count,
              bounds.allSatisfy({ !$0.isEmpty && $0.midX.isFinite && $0.midX >= box.minX && $0.midX <= box.maxX })
        else { return (line, 0) }
        var indices = text.text.indices.map { $0.utf16Offset(in: text.text) }
        indices.append(attributed.length)
        let offsets = indices.map { CTLineGetOffsetForStringIndex(line, $0, nil) }
        let modified = NSMutableAttributedString(attributedString: attributed)
        var origins: [CGFloat] = []
        for i in bounds.indices {
            let advance = offsets[i + 1] - offsets[i]
            guard advance > 0 else { return (line, 0) }
            origins.append((bounds[i].midX - box.minX) * width / box.width - advance / 2)
        }
        for i in origins.indices.dropLast() {
            let next = origins[i + 1] - origins[i]
            let advance = offsets[i + 1] - offsets[i]
            guard next >= advance * 0.45, next <= advance * 2.5 else { return (line, 0) }
            let range = NSRange(location: indices[i], length: indices[i + 1] - indices[i])
            modified.addAttribute(.init(kCTKernAttributeName as String), value: next - advance, range: range)
        }
        return (CTLineCreateWithAttributedString(modified), origins[0])
    }

    public func exportText(pageTexts: [String?], to url: URL) throws {
        let text = pageTexts.enumerated()
            .map { "— 第 \($0.offset + 1) 页 —\n\($0.element ?? "")" }
            .joined(separator: "\n\n")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            throw ScanError.exportFailed
        }
    }
}
