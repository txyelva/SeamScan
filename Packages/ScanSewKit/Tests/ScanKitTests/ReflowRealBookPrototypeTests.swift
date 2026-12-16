#if os(macOS)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import ScanKit

struct ReflowRealBookPrototypeTests {
    private struct Sample {
        let path: String
        let crop: CGRect

        var id: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }

        // Fixture screenshots include navigation, controls and sometimes a facing page.
        // These top-left rectangles select the input page, before OCR or route classification.
        init(_ path: String, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
            self.path = path
            crop = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }

        func image(in root: URL) throws -> CGImage {
            let url = root.appendingPathComponent(path + ".png")
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil), "Missing fixture: \(path)")
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let pixels = CGRect(x: crop.minX * CGFloat(image.width), y: crop.minY * CGFloat(image.height),
                                width: crop.width * CGFloat(image.width), height: crop.height * CGFloat(image.height))
            return try #require(image.cropping(to: pixels.integral))
        }
    }

    private static let samples = [
        Sample("seamscan-review/rev-01-cover-finger-edges", 0.037, 0.212, 0.964, 0.825),
        Sample("seamscan-review/rev-02-bio-slanted-finger", 0.053, 0.226, 0.550, 0.799),
        Sample("seamscan-review/rev-03-titlepage-corner", 0.079, 0.212, 0.923, 0.824),
        Sample("seamscan-review/rev-04-copyright-slanted-thumb", 0.063, 0.210, 0.909, 0.826),
        Sample("seamscan-review/rev-05-toc-edges", 0, 0.210, 0.999, 0.827),
        Sample("seamscan-review/rev-06-lineart-slanted-corner", 0.005, 0.212, 0.960, 0.826),
        Sample("scannerpro-ref/sp-text1", 0.035, 0.164, 0.960, 0.807),
        Sample("scannerpro-ref/sp-text2-straight", 0.020, 0.152, 0.947, 0.822),
        Sample("camera-raw/cam-01-cover", 0.14, 0.184, 0.81, 0.620),
        Sample("camera-raw/cam-02-copyright", 0.10, 0.232, 0.84, 0.630),
        Sample("camera-raw/cam-03-text1", 0.47, 0.190, 0.96, 0.553),
        Sample("camera-raw/cam-04-text2", 0.045, 0.197, 0.700, 0.642),
        Sample("camera-raw/cam-05-text3", 0.032, 0.168, 0.786, 0.604),
        Sample("camera-raw/cam-06-text4", 0.12, 0.205, 0.845, 0.642),
    ]

    private static let expected: [ReflowLayout.Kind] = [
        .image, .illustratedText, .image, .image, .image, .image, .text, .text,
        .image, .image, .image, .text, .image, .text,
    ]

    @Test func reflowsRealBookPagesWhenLocalFixturesAreProvided() throws {
        let env = ProcessInfo.processInfo.environment
        guard let fixturePath = env["REFLOW_FIXTURES"], let outputPath = env["REFLOW_OUT"] else {
            return
        }
        let root = URL(fileURLWithPath: fixturePath, isDirectory: true)
        let out = URL(fileURLWithPath: outputPath, isDirectory: true)
        let evidence = out.appendingPathComponent("evidence", isDirectory: true)
        try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
        let pdfURL = out.appendingPathComponent("track-b-reflow-book.pdf")
        let clock = ContinuousClock()
        var timings: [(ocr: Double, layout: Double, decode: Double)] = []
        var layouts: [ReflowLayout] = []
        var lineCounts: [Int] = []
        let exportStart = clock.now
        let ranges = try ReflowPDFExporter.write(to: pdfURL, pageCount: Self.samples.count) { index in
            let sample = Self.samples[index]
            let start = clock.now
            let image = try sample.image(in: root)
            let decoded = clock.now
            let lines = try ReflowOCR.recognize(image)
            let recognized = clock.now
            let layout = ReflowLayout.analyze(lines: lines, image: image)
            timings.append((Self.ms(decoded.duration(to: recognized)), Self.ms(recognized.duration(to: clock.now)),
                            Self.ms(start.duration(to: decoded))))
            lineCounts.append(lines.count)
            layouts.append(layout)
            let byHeight = lines.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            let tsv = byHeight.map { line in
                let r = line.boundingBox
                return String(format: "%.5f\t%.5f\t%.5f\t%.5f\t%.3f\t%@",
                              r.minX, r.minY, r.width, r.height, line.confidence, line.text)
            }.joined(separator: "\n")
            try tsv.write(to: evidence.appendingPathComponent(sample.id + ".tsv"), atomically: true, encoding: .utf8)
            return .init(image: image, layout: layout)
        }
        let exportMS = Self.ms(exportStart.duration(to: clock.now))

        let imagePDF = evidence.appendingPathComponent("source-image-baseline.pdf")
        try ReflowPDFExporter.write(to: imagePDF, pageCount: Self.samples.count) {
            .init(image: try Self.samples[$0].image(in: root), layout: .imagePage(reason: "同裁切原图基线"))
        }

        let raw = try #require(CGPDFDocument(pdfURL as CFURL))
        let pdf = try #require(PDFDocument(url: pdfURL))
        #expect(raw.numberOfPages == ranges.last?.upperBound)
        var markdown = ""
        var plain = ""
        var stats = "id\tkind\tlines\tdecode_ms\tocr_ms\tlayout_ms\tparagraph_line_counts\tpdf_range\timages\treason\tphoto\n"
        for index in Self.samples.indices {
            let sample = Self.samples[index]
            let layout = layouts[index]
            let pages = ranges[index]
            let images = pages.reduce(0) { $0 + ReflowPDFTests.imageCount(in: raw.page(at: $1)) }
            let expected = Self.expected[index]
            #expect(layout.kind == expected, "\(sample.id): \(layout.kind) vs \(expected)")
            if layout.kind == .image {
                #expect(images == 1)
            } else {
                #expect(images == (layout.kind == .illustratedText ? 1 : 0))
                let needle = String(layout.paragraphs[0].text.prefix(5))
                #expect(pages.contains { pdf.page(at: $0 - 1)?.string?.contains(needle) == true },
                        "\(sample.id): extract \(needle)")
            }
            let timing = timings[index]
            let counts = layout.paragraphs.map { String($0.sourceLineCount) }.joined(separator: ",")
            let times = String(format: "%.1f\t%.1f\t%.1f", timing.decode, timing.ocr, timing.layout)
            stats += "\(sample.id)\t\(layout.kind.rawValue)\t\(lineCounts[index])\t\(times)"
            stats += "\t\(counts)\t\(pages.lowerBound)-\(pages.upperBound)\t\(images)\t\(layout.reason)\t\(String(describing: layout.photo))\n"
            markdown += "# \(sample.id)\n\n\(layout.markdown)\n\n"
            plain += "[\(sample.id)]\n\(layout.plainText)\n\n"
        }
        stats += "total_export_ms\t\(String(format: "%.1f", exportMS))\n"
        try stats.write(to: evidence.appendingPathComponent("metrics.tsv"), atomically: true, encoding: .utf8)
        try markdown.write(to: out.appendingPathComponent("track-b-reflow-book.md"), atomically: true, encoding: .utf8)
        try plain.write(to: out.appendingPathComponent("track-b-reflow-book.txt"), atomically: true, encoding: .utf8)
        try Self.comparison(root: root, raw: raw, ranges: ranges, out: out)
    }

    private static func ms(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    private static func comparison(root: URL, raw: CGPDFDocument, ranges: [ClosedRange<Int>], out: URL) throws {
        let indexes = [0, 1, 3, 6, 7, 11]
        let rowHeight = 790
        let width = 1180
        let height = indexes.count * rowHeight + 70
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0.93, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        label("书页原图  /  OCR 输入裁切", x: 34, y: height - 42, in: context)
        label("方案 B  /  PDF 实际渲染", x: 620, y: height - 42, in: context)
        for (row, index) in indexes.enumerated() {
            let y = height - 70 - (row + 1) * rowHeight
            let sample = Self.samples[index]
            let image = try sample.image(in: root)
            let page = try #require(raw.page(at: ranges[index].lowerBound))
            let left = CGRect(x: 34, y: y + 25, width: 525, height: 705)
            let right = CGRect(x: 620, y: y + 25, width: 525, height: 705)
            let scale = min(left.width / CGFloat(image.width), left.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: left.midX - size.width / 2, y: left.midY - size.height / 2,
                                           width: size.width, height: size.height))
            context.saveGState()
            let paper = page.getBoxRect(.mediaBox)
            let zoom = min(right.width / paper.width, right.height / paper.height)
            let fitted = CGRect(x: right.midX - paper.width * zoom / 2, y: right.midY - paper.height * zoom / 2,
                                width: paper.width * zoom, height: paper.height * zoom)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(fitted)
            // The exporter writes unrotated media boxes. Apply our own scale because
            // getDrawingTransform centers the page at 1× when the target rectangle is larger.
            context.translateBy(x: fitted.minX, y: fitted.minY)
            context.scaleBy(x: zoom, y: zoom)
            context.translateBy(x: -paper.minX, y: -paper.minY)
            context.drawPDFPage(page)
            context.restoreGState()
            label(sample.id, x: 34, y: y + 747, in: context)
            label("PDF  p.\(ranges[index].lowerBound)", x: 620, y: y + 747, in: context)
        }
        let url = out.appendingPathComponent("track-b-compare-overview.jpg")
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let image = try #require(context.makeImage())
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        #expect(CGImageDestinationFinalize(writer))
    }

    private static func label(_ string: String, x: Int, y: Int, in context: CGContext) {
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 24, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ]))
        context.setFillColor(gray: 0.12, alpha: 1)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, context)
    }
}
#endif
