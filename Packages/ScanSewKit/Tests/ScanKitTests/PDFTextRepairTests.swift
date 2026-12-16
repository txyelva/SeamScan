import Foundation
import PDFKit
import ScanKit
import Testing

@Suite("PDF 文字层部首修复")
struct PDFTextRepairTests {
    /// A one-page PDF whose ToUnicode maps A, B, C to Kangxi radicals ⽂ ⼿ ⽬.
    private func radicalPDF() -> Data {
        textPDF(mappings: """
        1 beginbfchar
        <41> <2F42>
        endbfchar
        1 beginbfrange
        <42> <43> [<2F3F> <2F6C>]
        endbfrange
        1 beginbfrange
        <44> <45> <0058>
        endbfrange
        """, visibleText: "ABCDE")
    }

    private func textPDF(mappings: String, visibleText: String) -> Data {
        let cmap = """
        /CIDInit /ProcSet findresource begin
        12 dict begin
        begincmap
        /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
        /CMapName /Adobe-Identity-UCS def
        /CMapType 2 def
        1 begincodespacerange
        <00> <FF>
        endcodespacerange
        \(mappings)
        endcmap
        CMapName currentdict /CMap defineresource pop
        end
        end
        """
        let content = "BT /F1 24 Tf 72 700 Td (\(visibleText)) Tj ET"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 800] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /ToUnicode 6 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Length \(cmap.utf8.count) >>\nstream\n\(cmap)\nendstream"
        ]
        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    @Test("部首映射改写为统一汉字，增量更新可被 PDFKit 读取、检索")
    func repairsRadicals() throws {
        let original = radicalPDF()
        let before = try #require(PDFDocument(data: original))
        #expect(before.page(at: 0)?.string?.contains("⽂⼿⽬") == true)
        #expect(before.findString("文手目", withOptions: []).isEmpty)

        let (repaired, report) = PDFTextRepair.repairingRadicals(original)
        #expect(report.cmaps == 1 && report.mappings == 3)
        #expect(repaired.starts(with: original))
        let after = try #require(PDFDocument(data: repaired))
        #expect(after.pageCount == 1)
        #expect(after.page(at: 0)?.string?.contains("文手目XY") == true)
        #expect(after.findString("文手目", withOptions: []).count == 1)

        let again = PDFTextRepair.repairingRadicals(repaired)
        #expect(again.report == .init())
        #expect(again.data == repaired)
    }

    @Test("CJK 部首补充的单值、连续范围和非 BMP 统一字进入 PDF 文字层")
    func repairsSupplementRadicals() throws {
        let original = textPDF(mappings: """
        1 beginbfrange
        <41> <43> <2ED7>
        endbfrange
        2 beginbfchar
        <44> <2ED4>
        <45> <2EF1>
        endbfchar
        1 beginbfrange
        <46> <48> [<2EAA> <2F42> <2E80>]
        endbfrange
        """, visibleText: "ABCDEFGH")
        let before = try #require(PDFDocument(data: original)?.page(at: 0)?.string)
        #expect(before == "⻗⻘⻙⻔⻱⺪⽂⺀")

        let (repaired, report) = PDFTextRepair.repairingRadicals(original)
        #expect(report.cmaps == 1 && report.mappings == 7)
        #expect(repaired.starts(with: original))
        let after = try #require(PDFDocument(data: repaired))
        #expect(after.page(at: 0)?.string == "雨青韦门龜𤴔文⺀")
        #expect(after.findString("青韦门", withOptions: []).count == 1)
        #expect(PDFTextRepair.repairingRadicals(repaired).data == repaired)
    }

    @Test("改写同一 CMap 的部首时保留 U+2014 和 U+2015 的差异")
    func preservesBothDashCodePoints() throws {
        let original = textPDF(mappings: """
        3 beginbfchar
        <41> <2014>
        <42> <2015>
        <43> <2ED8>
        endbfchar
        """, visibleText: "ABC")
        let (repaired, report) = PDFTextRepair.repairingRadicals(original)
        #expect(report.cmaps == 1 && report.mappings == 1)
        let text = try #require(PDFDocument(data: repaired)?.page(at: 0)?.string)
        #expect(text.unicodeScalars.map(\.value) == [0x2014, 0x2015, 0x9752])
    }

    @Test("无部首、无 ToUnicode 或无法解析时原样返回")
    func leavesOtherPDFsAlone() {
        let plain = Data("%PDF-1.4\n1 0 obj\n<< >>\nendobj\ntrailer\n<< /Root 1 0 R >>\n%%EOF".utf8)
        #expect(PDFTextRepair.repairingRadicals(plain).data == plain)
        let clean = radicalPDF().replacingOccurrences("2F42", "6587").replacingOccurrences("2F3F", "624B")
            .replacingOccurrences("2F6C", "76EE")
        #expect(PDFTextRepair.repairingRadicals(clean).report.cmaps == 0)
    }
}

private extension Data {
    func replacingOccurrences(_ old: String, _ new: String) -> Data {
        Data(String(decoding: self, as: UTF8.self).replacingOccurrences(of: old, with: new).utf8)
    }
}
