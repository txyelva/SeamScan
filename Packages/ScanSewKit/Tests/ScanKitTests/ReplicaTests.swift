import Foundation
import CoreGraphics
import PDFKit
import ScanKit
import Testing

@Suite("原版逐行复刻")
struct ReplicaTests {
    @Test("同一物理行和版心跨字形与 AI 修正复用，拒绝跨行并按 ID 保持顺序")
    func sourceGeometry() throws {
        let words = "满行忠于原书开本一二三四五六七八九十"
        let source = ReplicaPage(recognition: [
            line("原书标题", x: 0.30, y: 0.85, width: 0.40, height: 0.055),
            line(words, x: 0.15, y: 0.70, width: 0.70),
            line(words, x: 0.15, y: 0.66, width: 0.70),
            line(words, x: 0.15, y: 0.62, width: 0.70),
            line("段尾短行", x: 0.15, y: 0.54, width: 0.17),
            line("12", x: 0.48, y: 0.07, width: 0.04),
        ])
        var output = source.lines.map { ["id": $0.id, "text": $0.original, "bold": false, "alignment": "original"] }
        output[0]["text"] = "原版标题"
        output[0]["bold"] = true
        output[0]["alignment"] = "center"
        func reply(_ rows: [[String: Any]]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: ["lines": rows]), as: UTF8.self)
        }
        let corrected = try source.correcting(with: reply(output))
        let size = CGSize(width: 344, height: 510)
        let frames = ReplicaPDFExporter.placements(for: source, canvas: size)
        #expect(frames == ReplicaPDFExporter.placements(for: corrected, canvas: size))
        #expect(corrected.lines[0].text == "原版标题")
        #expect(frames[1].alignment == .full)
        #expect(frames[4].alignment == .original)
        #expect(abs(frames[4].frame.minY / size.height - 0.54) < 0.005)
        #expect(frames[0].alignment == .center)
        #expect(abs(frames[0].frame.midX - size.width / 2) < 0.001)
        #expect(abs(frames[0].frame.minY - source.lines[0].box.minY * size.height) < 0.001)
        #expect(try source.correcting(with: reply(Array(output.dropLast()))) == correctedWithLastOriginal())
        output.swapAt(0, 1)
        #expect(try source.correcting(with: reply(output)) == corrected)
        output.swapAt(0, 1)
        output[0]["text"] = "原版\n题"
        #expect(try source.correcting(with: reply(output)).lines[0] == source.lines[0])
        output[0]["text"] = "标题多了一个字"
        #expect(try source.correcting(with: reply(output)).lines[0].text == "标题多了一个字")

        func correctedWithLastOriginal() -> ReplicaPage {
            var page = corrected
            page.lines[page.lines.count - 1] = source.lines[source.lines.count - 1]
            return page
        }
    }

    @Test("Diff 空结果、补漏、删字、样式别名及单行容错")
    func diffProtocol() throws {
        var page = ReplicaPage(recognition: [
            line("FIREANBLOOB", x: 0.2, y: 0.8, width: 0.6),
            line("多多一个字", x: 0.2, y: 0.7, width: 0.6),
            line("Original", x: 0.2, y: 0.6, width: 0.6),
            line("Center", x: 0.2, y: 0.5, width: 0.6)
        ])
        page.lines[0].bold = true
        page.lines[0].alignment = .right
        #expect(try page.correcting(with: #"{"edits":[]}"#) == page)
        let json = #"""
        {"edits":[null,{"id":"wrong","text":"x"},{"id":999,"text":"x"},
        {"id":1,"text":"this overlong line must not replace the actual text"},
        {"id":1,"text":"FIRE AND BLOOD"},{"id":2,"text":"多一个字","alignment":"justify"},
        {"id":3,"text":"bad\ntext"},{"id":3,"text":" "},{"id":3,"text":"Original!","alignment":"left"},
        {"id":4,"text":"C{enter}","alignment":"centered"}]}
        """#
        let corrected = try page.correcting(with: "More context {} ```json " + json + "``` done")
        #expect(corrected.lines.map(\.text) == ["FIRE AND BLOOD", "多一个字", "Original!", "C{enter}"])
        #expect(corrected.lines.map(\.alignment) == [.right, .full, .original, .center])
        #expect(corrected.lines[0].bold == true)
        #expect(corrected.lines.map(\.box) == page.lines.map(\.box))
        #expect(throws: AIRestoreError.self) { try page.correcting(with: "{}") }
    }

    @Test("歪斜正文的齐头、缩进、段尾和居中标题共用矩形版心")
    func skewedBody() {
        let text = "测试中文正文满行使用相同矩形版心边界来对齐"
        let body: [RecognizedText.Line] = (0..<12).map { index in
            let y = 0.72 - Double(index) * 0.039
            let left = 0.15 + (y - 0.5) * 0.06
            let right = 0.85 - (y - 0.5) * 0.02
            if index == 4 {
                return line(String(text.dropFirst(2)), x: left + 0.062, y: y, width: right - left - 0.062)
            }
            if index == 8 { return line("段尾短行。", x: left, y: y, width: 0.14) }
            return line(text, x: left, y: y, width: right - left)
        }
        let header = [
            line("原书标题", x: 0.40, y: 0.90, width: 0.2),
            line("VI", x: 0.17, y: 0.82, width: 0.025, height: 0.009),
            line("不拘一格", x: 0.20, y: 0.817, width: 0.11, height: 0.012),
        ]
        let source = ReplicaPage(recognition: header + body)
        let frames = ReplicaPDFExporter.placements(for: source, canvas: CGSize(width: 340, height: 510))
        let first = frames[header.count]
        #expect(frames[1].frame.minX == first.frame.minX)
        #expect(frames[1].frame.midY == frames[2].frame.midY)
        #expect(frames[1].frame.maxX <= frames[2].frame.minX + 0.001)
        for (index, item) in frames.dropFirst(header.count).enumerated() {
            let indent = index == 4 ? 2 * first.fontSize : 0
            #expect(abs(item.frame.minX - first.frame.minX - indent) < 0.001)
            #expect(abs(item.frame.maxX - first.frame.maxX) < 0.001)
            #expect(item.alignment == (index == 4 ? .indent : index == 8 ? .original : .full))
        }
        #expect(frames[0].alignment == .center)
        #expect(frames[0].frame.midX == first.frame.midX)
    }

    @Test("一页严格对应一页，按扫描比例，标题和首尾字可搜索")
    func physicalPDF() throws {
        let path = URL.temporaryDirectory.appending(path: "\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: path) }
        let image = try #require(CGContext(data: nil, width: 280, height: 430, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        let rows = (0..<100).map {
            line("Row\($0) opens and closes. End\($0)", x: 0.15, y: 0.97 - Double($0) * 0.009,
                 width: 0.72, height: 0.006)
        }
        let page = ReplicaPage(recognition: rows)
        let ranges = try ReplicaPDFExporter.write(to: path, pageCount: 2) { _ in (page, image) }
        let pdf = try #require(PDFDocument(url: path))
        let sheet = try #require(pdf.page(at: 0))
        let rect = sheet.bounds(for: .mediaBox)
        #expect(ranges == [1...1, 2...2] && pdf.pageCount == 2)
        #expect(abs(rect.width / rect.height - 280.0 / 430.0) < 0.0001)
        #expect(sheet.string?.contains("Row0 opens and closes. End0") == true)
        #expect(sheet.string?.contains("Row99 opens and closes. End99") == true)
    }

    @Test("指定实测样本逐页保导并保留识别行框")
    func fivePageFixture() async throws {
        guard let folder = ProcessInfo.processInfo.environment["SCANSEW_REPLICA_FIXTURE"] else { return }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        let sources = (1...5).map { url.appending(path: "source-pages/page-\($0).jpg") }
        let output = url.appending(path: "offline-facsimile.pdf")
        let book = try await ReflowPipeline().prepareReplica(sources: sources)
        let pages = try #require(book.replicaPages)
        let ranges = try await book.write(to: output)
        #expect(ranges.pdfPageRanges == [1...1, 2...2, 3...3, 4...4, 5...5])
        let pdf = try #require(PDFDocument(url: output))
        #expect(pdf.pageCount == sources.count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(pages).write(to: url.appending(path: "ocr-lines.json"), options: .atomic)
        let actual = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }
        try encoder.encode(actual).write(to: url.appending(path: "vector-extracted.json"), options: .atomic)
        for (index, page) in pages.enumerated() {
            try #require(!page.lines.isEmpty, "Page \(index + 1) needs physical lines")
            let text = actual[index]
            let normalize: (String) -> String = { String($0.filter { !$0.isWhitespace }) }
            for line in [page.lines.first, page.lines.last].compactMap({ $0 }) {
                #expect(normalize(text).contains(normalize(line.original)), "Page \(index + 1) edge line: \(line.id)")
            }
        }
    }

    private func line(_ text: String, x: Double, y: Double, width: Double, height: Double = 0.025) -> RecognizedText.Line {
        .init(text: text, boundingBox: CGRect(x: x, y: y, width: width, height: height), confidence: 1)
    }
}
