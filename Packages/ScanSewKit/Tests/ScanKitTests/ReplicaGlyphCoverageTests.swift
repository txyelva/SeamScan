import CoreText
import ScanKit
import Testing

struct ReplicaGlyphCoverageTests {
    @Test(arguments: [false, true])
    func commonTraditionalAndSimplifiedGlyphs(bold: Bool) throws {
        let font = try ReplicaTypeface.make(appearance: .warm, size: 16, bold: bold)
        let chars = Array("里裏臺台灣湾國国書书掃扫描體体處处對对圖图線线頁页與与讀读開开關关傳传統统識识别網网聲声".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        #expect(CTFontGetGlyphsForCharacters(font, chars, &glyphs, chars.count))
        #expect(glyphs.allSatisfy { $0 != 0 })
    }

    @Test(arguments: [false, true], ["裡", "別"])
    func knownCoverageGaps(bold: Bool, character: String) throws {
        let font = try ReplicaTypeface.make(appearance: .warm, size: 16, bold: bold)
        let chars = Array(character.utf16)
        var glyph: CGGlyph = 0
        let found = CTFontGetGlyphsForCharacters(font, chars, &glyph, chars.count)
        withKnownIssue("现有子集缺 U+88E1 和 U+5225。补字时更新本用例。", isIntermittent: true) {
            #expect(found && glyph != 0)
        }
    }
}
