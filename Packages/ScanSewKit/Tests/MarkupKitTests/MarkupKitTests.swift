import Foundation
import MarkupKit
import Testing

struct MarkupKitTests {
    private static let opaque = MarkupColor(red: 0, green: 255, blue: 128)
    private static let transparent = MarkupColor(red: 255, green: 0, blue: 0, alpha: 0)
    private static let items: [MarkupItem] = [
        .rect(bounds: .zero, color: transparent, lineWidth: 0),
        .arrow(start: CGPoint(x: -0.5, y: 0), end: CGPoint(x: 40_000, y: 1.5),
               color: opaque, lineWidth: 0.5),
        .text(origin: .zero, text: "标注\n🙂", color: opaque, fontSize: 12.5),
        .counter(center: CGPoint(x: 0.5, y: 0), number: Int.max, color: opaque, radius: 16),
        .mosaic(points: [.zero, CGPoint(x: 400, y: 0.5)], radius: 1.5),
        .highlight(bounds: CGRect(x: 0.5, y: 24, width: 120, height: 0.25), color: transparent),
    ]

    @Test(arguments: items)
    func codableRoundTrip(item: MarkupItem) throws {
        let data = try JSONEncoder().encode(item)
        #expect(try JSONDecoder().decode(MarkupItem.self, from: data) == item)
    }

    @Test func mosaicReusesStitchRedaction() throws {
        let emptyStroke = MarkupItem.mosaic(points: [], radius: 0)
        #expect(try JSONDecoder().decode(MarkupItem.self, from: JSONEncoder().encode(emptyStroke)) == emptyStroke)
        let redaction = try #require(Self.items[4].stitchRedaction)
        #expect(redaction.kind == .mosaic)
        #expect(redaction.points == [.zero, CGPoint(x: 400, y: 0.5)])
        #expect(redaction.radius == 1.5)
        #expect(Self.items[0].stitchRedaction == nil)
    }
}
