// Reapply the current filters and the library's JPEG encoding to exported
// rasters. This isolates sensitivity to the filters on the supplied pixels.
import Foundation

struct FilterLine: Encodable {
    let text: String
    let centerY: Double
}

struct FilterResult: Encodable {
    let file: String
    let filter: String
    let recognizer: String
    let lines: [FilterLine]
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let enhancer = CoreImageEnhancer()
let scan = VisionTextRecognizer()
let encoder = JSONEncoder()
for path in CommandLine.arguments.dropFirst(2) {
    let url = URL(fileURLWithPath: path)
    let raster = try ImageFile.load(url)
    for filter in ScanFilter.allCases {
        let image = try enhancer.apply(filter, to: raster)
        let jpeg = output.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-\(filter.rawValue).jpg")
        try ImageFile.write(image, to: jpeg, format: .jpeg)
        let decoded = try ImageFile.load(jpeg)
        let results = [("ScanKit", try await scan.recognize(decoded).lines),
                       ("ReflowOCR", try ReflowOCR.recognize(decoded))]
        for (name, rows) in results {
            let lines = rows.map { FilterLine(text: $0.text, centerY: 1 - $0.boundingBox.midY) }
            let result = FilterResult(file: url.lastPathComponent, filter: filter.rawValue, recognizer: name, lines: lines)
            print(String(decoding: try encoder.encode(result), as: UTF8.self))
        }
    }
}
