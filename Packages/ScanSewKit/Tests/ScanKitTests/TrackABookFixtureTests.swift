import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ScanKit

@Suite(.serialized)
struct TrackABookFixtureTests {
    @Test func renderComparison() throws {
        guard let directory = ProcessInfo.processInfo.environment["TRACK_A_EXPORT"],
              let fixturePath = ProcessInfo.processInfo.environment["SCANSEW_POLISH_FIXTURES"] else { return }
        let output = URL(fileURLWithPath: directory)
        let fixtures = URL(fileURLWithPath: fixturePath)
        func load(_ path: String) throws -> CGImage {
            let source = try #require(CGImageSourceCreateWithURL(fixtures.appending(path: path) as CFURL, nil))
            return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        }
        let frames: [(String, String, [CGPoint])] = [
            ("cam-03", "cam-03-text1.png", [.init(x: 132, y: 464), .init(x: 1235, y: 464), .init(x: 1235, y: 1520), .init(x: 640, y: 1459)]),
            ("cam-04", "cam-04-text2.png", [.init(x: 235, y: 553), .init(x: 924, y: 577), .init(x: 894, y: 1753), .init(x: 79, y: 1671)]),
            ("cam-05", "cam-05-text3.png", [.init(x: 162, y: 476), .init(x: 829, y: 501), .init(x: 999, y: 1605), .init(x: 139, y: 1640)]),
            ("cam-06", "cam-06-text4.png", [.init(x: 248, y: 584), .init(x: 967, y: 624), .init(x: 1091, y: 1673), .init(x: 227, y: 1726)]),
        ]
        var pages: [(String, CGImage, CGImage)] = []
        let detector = VisionDocumentDetector()
        for (id, file, corners) in frames {
            let image = try load("camera-raw/\(file)")
            let points = corners.map { CGPoint(x: $0.x / Double(image.width), y: 1 - $0.y / Double(image.height)) }
            let quad = DocumentQuad(topLeft: points[0], topRight: points[1], bottomRight: points[2], bottomLeft: points[3])
            let bounds = CGRect(x: corners.map(\.x).min()!, y: corners.map(\.y).min()!,
                                width: corners.map(\.x).max()! - corners.map(\.x).min()!,
                                height: corners.map(\.y).max()! - corners.map(\.y).min()!)
            let crop = try #require(image.cropping(to: bounds))
            pages.append((id, crop, try detector.perspectiveCorrect(image, quad: quad)))
        }
        for sample in PolishFixtures.samples {
            let review = try PolishFixtures.image(sample)
            // The biography was captured mid-swipe with the blank facing page still visible.
            let crop = sample.name == "rev-02"
                ? try #require(review.cropping(to: CGRect(x: 0, y: 0, width: 655, height: review.height))) : review
            pages.append((sample.name, crop, crop))
        }
        #if TRACK_A_BASELINE
        let phase = "baseline"
        #else
        let phase = "dewarp"
        #endif
        #if !TRACK_A_BASELINE
        var booklet: [(String, BookLayoutNormalizer.Page)] = []
        #endif
        for (id, crop, prepared) in pages {
            let polishOptions = PagePolish.Options(cleanEdges: id != "cam-05")
            let polished = try PagePolish().apply(to: prepared, options: polishOptions)
            let color = polished.image
            let filtered = try ScanLook().apply(color, mode: .color)
            #if TRACK_A_BASELINE
            let result = try LegacyTrackADewarp().apply(filteredForAnalysis: color, rendering: filtered)
            let didMap = result !== filtered
            #else
            let dewarp = Dewarp()
            let analysis = dewarp.analyze(color)
            let mapping = analysis.map { DewarpMapping($0, width: color.width, height: color.height) }
            let result = try mapping.map { try dewarp.apply(filtered, mapping: $0) } ?? filtered
            do {
                let style: BookLayoutNormalizer.Style = ["cam-04", "cam-05", "cam-06", "rev-02", "rev-04"].contains(id) ? .text : .artwork
                booklet.append((id, .init(result, style: style)))
                if ProcessInfo.processInfo.environment["TRACK_A_TIMING"] != nil {
                    let ratio = Double(color.width) / Double(color.height)
                    let w = Int((12_192_768 * ratio).squareRoot().rounded())
                    let h = Int((Double(w) / ratio).rounded())
                    let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                    ctx.interpolationQuality = .high
                    ctx.draw(color, in: CGRect(x: 0, y: 0, width: w, height: h))
                    let enlarged = try #require(ctx.makeImage())
                    let start = ContinuousClock.now
                    let largeMapping = dewarp.mapping(for: enlarged)
                    if let largeMapping { _ = try dewarp.apply(enlarged, mapping: largeMapping) }
                    let duration = start.duration(to: .now).components
                    let ms = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
                    print("[12mp] \(id) \(w)x\(h) \(ms) ms map=\(largeMapping != nil)")
                }
                if let analysis {
                    let gain: Double = analysis.horizontal.map { (nodes: [Double]) -> Double in
                        let intervals: Double = Double(nodes.count - 1)
                        let width: Double = Double(color.width)
                        let scales: [Double] = zip(nodes.dropFirst(), nodes).map { next, current in
                            let delta: Double = next - current
                            return delta * intervals / width
                        }
                        return scales.max()!
                    } ?? 1
                    print("[surface] \(id) tracks=\(analysis.lineCount) error=\(analysis.fitError) pitch=\(analysis.pitch) maxShift=\(analysis.maxShift) maxScale=\(gain)")
                }
            }
            let didMap = mapping != nil
            #endif
            print("[track-a] \(id) \(color.width)x\(color.height) \(polished.report) map=\(didMap)")
            for (label, image) in [("raw", crop), ("polished", color), (phase, result)] {
                try PolishFixtures.writeJPEG(image, to: output.appending(path: "\(id)-\(label).jpg"), quality: 0.97)
            }
        }
        #if !TRACK_A_BASELINE
        let layout = BookLayoutNormalizer(heightToWidth: 1.44, outputWidth: 1200)
        for ((id, _), result) in zip(booklet, try layout.normalize(booklet.map(\.1))) {
            print("[layout] \(id) \(result.placement)")
            try PolishFixtures.writeJPEG(result.image, to: output.appending(path: "\(id)-layout.jpg"), quality: 0.97)
        }
        #endif
    }
}
