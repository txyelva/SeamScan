import AcceptanceModel
import Testing

@Test func findsObservedDisplacementInSourcePixels() {
    let before = frame([("first", 210), ("second", 270), ("duplicate", 326), ("duplicate", 400)])
    let after = frame([("first", 160), ("second", 220), ("duplicate", 200)])
    let result = measureDisplacement(before, after, scale: 3, pixelTolerance: 3)
    #expect(result.expected == 150)
    #expect(result.count == 2)
}

@Test func rejectsMissingOrInconsistentAnchors() {
    let before = frame([("first", 210), ("second", 270)])
    let one = frame([("first", 160)])
    let inconsistent = frame([("first", 160), ("second", 213)])
    #expect(measureDisplacement(before, one, scale: 3, pixelTolerance: 3).expected == nil)
    #expect(measureDisplacement(before, inconsistent, scale: 3, pixelTolerance: 3).expected == nil)
}

@Test func usesNativeContentOffsetForTinyOverlapAndBounce() {
    let start = frame([], origin: -200)
    let after = frame([], origin: -892)
    #expect(measureDisplacement(start, after, scale: 3, pixelTolerance: 3).expected == 2076)
    #expect(measureDisplacement(after, after, scale: 3, pixelTolerance: 3).expected == 0)
    #expect(measureDisplacement(after, start, scale: 3, pixelTolerance: 3).expected == -2076)
}

private func frame(_ rows: [(String, Double)], origin: Double? = nil) -> AcceptanceCapture.Frame {
    .init(image: "fixture.png", pointsWide: 400, viewportTop: 100, viewportBottom: 800,
          anchors: rows.map { .init(key: $0.0, minY: $0.1, maxY: $0.1 + 40) }, contentOrigin: origin)
}

@Test func toleratesOnePointOfAccessibilityHeightRounding() {
    let before = frame([("first", 210), ("second", 270)])
    let after = AcceptanceCapture.Frame(
        image: "fixture.png", pointsWide: 400, viewportTop: 100, viewportBottom: 800,
        anchors: [.init(key: "first", minY: 160, maxY: 201), .init(key: "second", minY: 220, maxY: 261)],
        contentOrigin: nil
    )
    #expect(measureDisplacement(before, after, scale: 3, pixelTolerance: 3).expected == 150)
}
