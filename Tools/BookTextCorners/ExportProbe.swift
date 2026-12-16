// This file is appended to the unmodified ScanKit model/layout/export sources
// by run-export-probe.sh. It exercises the production PDF writers on macOS.
import Foundation
import ImageIO
import PDFKit
import Vision

struct ProbeLine: Decodable {
    let text: String
    let confidence: Double
    let quad: [[Double]]

    var recognized: RecognizedText.Line {
        let xs = quad.map { $0[0] }
        let ys = quad.map { $0[1] }
        let left = xs.min() ?? 0, right = xs.max() ?? 0
        let top = ys.min() ?? 0, bottom = ys.max() ?? 0
        return .init(text: text, boundingBox: CGRect(x: left, y: 1 - bottom, width: right - left, height: bottom - top),
                     confidence: confidence)
    }
}

struct ProbePage: Decodable {
    let original: String
    let flattened: String
    let lines: [ProbeLine]
    let inverseLines: [ProbeLine]
    let terms: [String]
}

func image(at path: String) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    return image
}

func exportScan(_ pages: [ProbePage], to url: URL, flattened: Bool) throws {
    try PDFKitExporter().exportPDF(pageCount: pages.count, pageSize: .fitImage, includeTextLayer: true, to: url) { index in
        let page = pages[index]
        let lines = flattened ? page.lines : page.inverseLines
        return ExportPage(image: try image(at: flattened ? page.flattened : page.original),
                          text: RecognizedText(lines: lines.map(\.recognized)))
    }
}

func independentTermBoxes(in image: CGImage, terms: [String]) throws -> [String: [CGRect]] {
    let request = VNRecognizeTextRequest()
    request.revision = VNRecognizeTextRequestRevision3
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    request.usesLanguageCorrection = true
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    var boxes: [String: [CGRect]] = [:]
    for line in request.results ?? [] {
        guard let text = line.topCandidates(1).first else { continue }
        for term in terms {
            guard let range = text.string.range(of: term),
                  let unit = try text.boundingBox(for: range)?.boundingBox else { continue }
            boxes[term, default: []].append(CGRect(x: unit.minX * CGFloat(image.width),
                y: unit.minY * CGFloat(image.height), width: unit.width * CGFloat(image.width),
                height: unit.height * CGFloat(image.height)))
        }
    }
    return boxes
}

func reportSelection(_ pdf: PDFDocument, raster: CGImage, page index: Int, terms: [String], label: String) throws {
    guard let page = pdf.page(at: index) else { throw ScanError.exportFailed }
    let references = try independentTermBoxes(in: raster, terms: terms)
    for term in terms {
        let hits = pdf.findString(term, withOptions: []).filter { $0.pages.contains(page) }
        guard hits.count == 1, let reference = references[term], reference.count == 1 else {
            print("selection \(label) \(index + 1) \(term) pdf=\(hits.count) vision=\(references[term]?.count ?? 0)")
            continue
        }
        let a = hits[0].bounds(for: page), b = reference[0]
        let errors = [abs(a.minX - b.minX), abs(a.maxX - b.maxX), abs(a.minY - b.minY), abs(a.maxY - b.maxY)]
        let midpoint = hypot(a.midX - b.midX, a.midY - b.midY)
        print("selection \(label) \(index + 1) \(term) edge_px=\(errors.max() ?? 0) midpoint_px=\(midpoint)")
    }
}

let manifest = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let pages = try JSONDecoder().decode([ProbePage].self, from: Data(contentsOf: manifest))
guard pages.allSatisfy({ $0.lines.map(\.text) == $0.inverseLines.map(\.text) }) else {
    throw ScanError.exportFailed
}
let unflattened = destination.appendingPathComponent("scan-prototype-unflattened.pdf")
let flattened = destination.appendingPathComponent("scan-prototype-flattened.pdf")
try exportScan(pages, to: unflattened, flattened: false)
try exportScan(pages, to: flattened, flattened: true)
guard let unflattenedPDF = PDFDocument(url: unflattened), let flattenedPDF = PDFDocument(url: flattened) else {
    throw ScanError.exportFailed
}
var roles: [[String: String]] = []
for (index, page) in pages.enumerated() {
    let a = unflattenedPDF.page(at: index)?.string
    let b = flattenedPDF.page(at: index)?.string
    let aCharacters = a?.filter { !$0.isWhitespace }
    let bCharacters = b?.filter { !$0.isWhitespace }
    print("text page \(index + 1) input_match=true pdfkit_text_match=\(aCharacters == bCharacters)"
          + " pdfkit_before=\(aCharacters?.count ?? 0) pdfkit_after=\(bCharacters?.count ?? 0)")
    if !page.terms.isEmpty {
        try reportSelection(unflattenedPDF, raster: image(at: page.original), page: index, terms: page.terms, label: "before")
        try reportSelection(flattenedPDF, raster: image(at: page.flattened), page: index, terms: page.terms, label: "after")
    }
}
let ebook = destination.appendingPathComponent("reflow-prototype.pdf")
let ranges = try ReflowPDFExporter.write(to: ebook, pageCount: pages.count) { index in
    let page = pages[index]
    let raster = try image(at: page.flattened)
    let layout = ReflowLayout.analyze(lines: page.lines.map(\.recognized), image: raster)
    roles.append(["kind": layout.kind.rawValue, "header": layout.header ?? "",
                  "title": layout.title ?? "", "footer": layout.pageNumber ?? "",
                  "body": layout.paragraphs.map(\.text).joined(separator: "\n")])
    return .init(image: raster, layout: layout)
}
print("reflow PDF source-page ranges \(ranges)")
try JSONEncoder().encode(roles).write(to: destination.appendingPathComponent("reflow-roles.json"), options: .atomic)
