import CoreGraphics
import Foundation
import CoreText
@testable import ScanKit
import Testing

struct ReplicaTypefaceTests {
    @Test("密排正文与短尾行锁定同字号，页眉碎片留间距")
    func uniformBody() throws {
        let full = "正文满行包含的全部简体汉字都要使用唯一的字号来绘制"
        let entries: [(String, CGRect)] = [
            ("002", .init(x: 0.13, y: 0.91, width: 0.08, height: 0.012)),
            ("FIREANDBLOOD", .init(x: 0.20, y: 0.91, width: 0.24, height: 0.014)),
            (full, .init(x: 0.13, y: 0.79, width: 0.73, height: 0.03)),
            (full, .init(x: 0.13, y: 0.74, width: 0.73, height: 0.03)),
            (full, .init(x: 0.13, y: 0.69, width: 0.73, height: 0.03)),
            ("是空中霸王。", .init(x: 0.13, y: 0.64, width: 0.18, height: 0.03))
        ]
        let page = ReplicaPage(recognition: entries.map { .init(text: $0.0, boundingBox: $0.1, confidence: 1) })
        let frames = try ReplicaPDFExporter.fittedPlacements(for: page, canvas: .init(width: 360, height: 524), appearance: .warm)
        let headers = frames.prefix(2).sorted { $0.frame.minX < $1.frame.minX }
        #expect(headers[0].frame.maxX < headers[1].frame.minX)
        let body = zip(page.lines, frames).filter { $0.1.body }
        #expect(body.count == 4)
        let size = try #require(body.first?.1.fontSize)
        for (line, frame) in body {
            let vector = try ReplicaPDFExporter.typeset(line.text, appearance: .warm, size: frame.fontSize,
                                                       bold: false, width: frame.frame.width,
                                                       justified: frame.alignment == .full, locksSize: true)
            for run in CTLineGetGlyphRuns(vector) as NSArray as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let font = try #require(attributes[kCTFontAttributeName] as! CTFont?)
                #expect(abs(CTFontGetSize(font) - size) < 0.01)
            }
        }
    }

    @Test("书纸和纯白的常用简体字全部命中内嵌宋体", arguments: [false, true])
    func simplifiedChineseUsesBundledFont(bold: Bool) throws {
        let sample = "《不拘一格》国、读、这、书、将、对、创、们、领、导、为、驱、坛"
        let name = bold ? "ScanSewNotoSerifSC-SemiBold" : "ScanSewNotoSerifSC-Regular"
        for paper in [ReflowStyle.Paper.warm, .white] {
            let line = try ReplicaPDFExporter.typeset(sample, appearance: paper, size: 18,
                                                       bold: bold, width: 800, justified: false)
            let runs = CTLineGetGlyphRuns(line) as NSArray as! [CTRun]
            #expect(runs.reduce(0) { $0 + CTRunGetGlyphCount($1) } == sample.count)
            for run in runs {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let font = try #require(attributes[kCTFontAttributeName] as! CTFont?)
                #expect(CTFontCopyPostScriptName(font) as String == name)
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
                #expect(glyphs.allSatisfy { $0 != 0 })
            }
        }
    }
}
