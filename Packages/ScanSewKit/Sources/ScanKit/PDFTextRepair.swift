import Foundation

/// Fixes the text layer of WebKit-generated PDFs.
///
/// CJK fonts can share a glyph between a unified ideograph and a Kangxi or Supplement radical.
/// WebKit may choose the radical's code point when it writes the ToUnicode CMap. This pass
/// replaces those extraction targets with their unified ideographs in an incremental PDF
/// update. Glyphs, page content and drawing positions stay intact.
/// Any parse failure returns the input unchanged.
public enum PDFTextRepair {
    public struct Report: Equatable, Sendable {
        public var cmaps = 0
        public var mappings = 0
        public init() {}
    }

    public static func repairingRadicals(_ data: Data) -> (data: Data, report: Report) {
        let bytes = [UInt8](data)
        var report = Report()
        guard let trailer = lastTrailer(bytes) else { return (data, report) }
        var objects: [Int] = []
        for number in toUnicodeReferences(bytes) where !objects.contains(number) { objects.append(number) }
        guard !objects.isEmpty else { return (data, report) }

        var replacements: [(number: Int, stream: [UInt8])] = []
        for number in objects {
            guard let stream = streamContent(of: number, in: bytes),
                  let text = String(bytes: stream, encoding: .isoLatin1),
                  let (rewritten, changed) = rewriteCMap(text), changed > 0 else { continue }
            replacements.append((number, Array(rewritten.utf8)))
            report.cmaps += 1
            report.mappings += changed
        }
        guard !replacements.isEmpty else { return (data, report) }

        var output = bytes
        if output.last != 0x0A { output.append(0x0A) }
        var offsets: [(Int, Int)] = []
        for replacement in replacements {
            offsets.append((replacement.number, output.count))
            output += Array("\(replacement.number) 0 obj\n<< /Length \(replacement.stream.count) >>\nstream\n".utf8)
            output += replacement.stream
            output += Array("\nendstream\nendobj\n".utf8)
        }
        let xref = output.count
        var table = "xref\n"
        for (number, offset) in offsets.sorted(by: { $0.0 < $1.0 }) {
            table += "\(number) 1\n" + String(format: "%010d 00000 n \n", offset)
        }
        table += "trailer\n<< \(trailer.entries) /Prev \(trailer.startxref) >>\nstartxref\n\(xref)\n%%EOF\n"
        output += Array(table.utf8)
        return (Data(output), report)
    }

    // MARK: Unicode

    // Unicode 17.0 Equivalent_Unified_Ideograph, restricted to CJK Radicals Supplement.
    // © 2025 Unicode, Inc. Used under the Unicode License v3 (see Resources/Unicode-LICENSE.txt).
    // https://www.unicode.org/Public/17.0.0/ucd/EquivalentUnifiedIdeograph.txt
    // Index zero is U+2E81. A zero entry means Unicode defines no equivalent.
    private static let supplementBase: UInt32 = 0x2E81
    private static let supplementIdeographs: [UInt32] = [
        0x5382, 0x4E5B, 0x4E5A, 0x4E59, 0x4EBB, 0x5182, 0x20628, 0x5200,
        0x5202, 0x535C, 0x353E, 0x5C0F, 0x5C0F, 0x5140, 0x5C23, 0x5C22,
        0x21BC2, 0x5DF3, 0x5E7A, 0x5F51, 0x2B739, 0x5FC4, 0x5FC3, 0x624C,
        0x6535, 0, 0x65E1, 0x65E5, 0x6708, 0x6B7A, 0x6BCD, 0x6C11,
        0x6C35, 0x6C3A, 0x706C, 0x722B, 0x722B, 0x4E2C, 0x725B, 0x72AD,
        0x738B, 0x24D14, 0x76EE, 0x793A, 0x793B, 0x25AD7, 0x7CF9, 0x7E9F,
        0x7F53, 0x7F52, 0x34C1, 0x5197, 0x2626B, 0x7F8A, 0x2634C, 0x2634B,
        0x8002, 0x8080, 0x807F, 0x8089, 0x26951, 0x8279, 0x8279, 0x8279,
        0x864E, 0x8864, 0x8980, 0x897F, 0x89C1, 0x89D2, 0x278B2, 0x8BA0,
        0x8D1D, 0x27FB7, 0x8F66, 0x8FB6, 0x8FB6, 0x8FB6, 0x9091, 0x9485,
        0x9577, 0x9578, 0x957F, 0x95E8, 0x28E0F, 0x961D, 0x96E8, 0x9752,
        0x97E6, 0x9875, 0x98CE, 0x98DE, 0x98DF, 0x2967F, 0x98E0, 0x9963,
        0x29810, 0x9A6C, 0x9AA8, 0x9B3C, 0x9C7C, 0x9E1F, 0x5364, 0x9EA6,
        0x9EC4, 0x9EFE, 0x6589, 0x9F50, 0x6B6F, 0x9F7F, 0x7ADC, 0x9F99,
        0x9F9C, 0x4E80, 0x9F9F,
    ]

    static func normalized(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        scalars.flatMap { scalar -> [Unicode.Scalar] in
            let index = Int(scalar.value) - Int(supplementBase)
            if supplementIdeographs.indices.contains(index), supplementIdeographs[index] != 0,
               let ideograph = Unicode.Scalar(supplementIdeographs[index]) {
                return [ideograph]
            }
            guard (0x2F00...0x2FDF).contains(scalar.value) else { return [scalar] }
            return Array(String(scalar).precomposedStringWithCompatibilityMapping.unicodeScalars)
        }
    }

    // MARK: CMap

    /// Returns the rewritten CMap and the number of changed mappings, or nil when the CMap is not understood.
    static func rewriteCMap(_ text: String) -> (String, Int)? {
        guard let firstBlock = [text.range(of: "beginbfchar"), text.range(of: "beginbfrange")]
                .compactMap({ $0?.lowerBound }).min(),
              let end = text.range(of: "endcmap") else { return nil }
        // Back up to the count token before the first block (e.g. "12 beginbfchar").
        var prefixEnd = firstBlock
        while prefixEnd > text.startIndex {
            let previous = text.index(before: prefixEnd)
            if text[previous].isNumber || text[previous] == " " { prefixEnd = previous } else { break }
        }
        let body = text[firstBlock..<end.lowerBound]
        var mappings: [(source: String, target: [UInt16])] = []
        var changed = 0
        var scanner = Tokenizer(String(body))
        while let token = scanner.next() {
            switch token {
            case "beginbfchar":
                while let source = scanner.next(), source != "endbfchar" {
                    guard let target = scanner.next(), let units = hexUnits(target) else { return nil }
                    mappings.append((source, units))
                }
            case "beginbfrange":
                while let low = scanner.next(), low != "endbfrange" {
                    guard let high = scanner.next(), let lowValue = hexValue(low), let highValue = hexValue(high),
                          highValue >= lowValue, highValue - lowValue < 65_536, let target = scanner.next() else { return nil }
                    let width = low.count - 2
                    if target == "[" {
                        var index = lowValue
                        while let item = scanner.next(), item != "]" {
                            guard let units = hexUnits(item) else { return nil }
                            mappings.append((hex(index, width: width), units))
                            index += 1
                        }
                    } else {
                        guard var units = hexUnits(target), !units.isEmpty else { return nil }
                        for value in lowValue...highValue {
                            mappings.append((hex(value, width: width), units))
                            units[units.count - 1] &+= 1
                        }
                    }
                }
            default:
                continue
            }
        }
        guard !mappings.isEmpty else { return nil }
        var lines: [String] = []
        for mapping in mappings {
            let scalars = String(decoding: mapping.target, as: UTF16.self).unicodeScalars.map { $0 }
            let fixed = normalized(scalars)
            if fixed != scalars { changed += 1 }
            let units = String(String.UnicodeScalarView(fixed)).utf16.map { String(format: "%04X", $0) }.joined()
            lines.append("\(mapping.source) <\(units)>")
        }
        var blocks = ""
        var start = 0
        while start < lines.count {
            let chunk = lines[start..<min(start + 100, lines.count)]
            blocks += "\(chunk.count) beginbfchar\n" + chunk.joined(separator: "\n") + "\nendbfchar\n"
            start += 100
        }
        return (String(text[..<prefixEnd]) + blocks + String(text[end.lowerBound...]), changed)
    }

    private struct Tokenizer {
        let characters: [Character]
        var index = 0
        init(_ text: String) { characters = Array(text) }

        mutating func next() -> String? {
            while index < characters.count, characters[index].isWhitespace { index += 1 }
            guard index < characters.count else { return nil }
            let c = characters[index]
            if c == "<" {
                var token = ""
                while index < characters.count {
                    token.append(characters[index])
                    index += 1
                    if token.last == ">" { break }
                }
                return token.filter { !$0.isWhitespace }
            }
            if c == "[" || c == "]" {
                index += 1
                return String(c)
            }
            var token = ""
            while index < characters.count, !characters[index].isWhitespace, !"<[]".contains(characters[index]) {
                token.append(characters[index])
                index += 1
            }
            return token
        }
    }

    private static func hexValue(_ token: String) -> Int? {
        guard token.hasPrefix("<"), token.hasSuffix(">") else { return nil }
        return Int(token.dropFirst().dropLast(), radix: 16)
    }

    private static func hexUnits(_ token: String) -> [UInt16]? {
        guard token.hasPrefix("<"), token.hasSuffix(">") else { return nil }
        let digits = Array(token.dropFirst().dropLast())
        guard digits.count % 4 == 0, !digits.isEmpty else { return nil }
        return stride(from: 0, to: digits.count, by: 4).compactMap { UInt16(String(digits[$0..<$0 + 4]), radix: 16) }
    }

    private static func hex(_ value: Int, width: Int) -> String {
        "<" + String(format: "%0\(width)X", value) + ">"
    }

    // MARK: PDF structure

    /// Byte search without copying. `before` bounds a backwards search (exclusive end of the match).
    private static func find(_ needle: String, in bytes: [UInt8], from start: Int = 0, before: Int? = nil,
                             backwards: Bool = false) -> Int? {
        let pattern = Array(needle.utf8)
        let limit = min(before ?? bytes.count, bytes.count) - pattern.count
        guard !pattern.isEmpty, limit >= start else { return nil }
        return bytes.withUnsafeBufferPointer { buffer -> Int? in
            func matches(_ i: Int) -> Bool {
                guard buffer[i] == pattern[0] else { return false }
                for j in 1..<pattern.count where buffer[i + j] != pattern[j] { return false }
                return true
            }
            if backwards {
                var i = limit
                while i >= start {
                    if matches(i) { return i }
                    i -= 1
                }
            } else {
                var i = start
                while i <= limit {
                    if matches(i) { return i }
                    i += 1
                }
            }
            return nil
        }
    }

    private static func isDelimiter(_ byte: UInt8) -> Bool {
        [0x20, 0x0A, 0x0D, 0x09, 0x0C, 0x00, 0x2F, 0x3C, 0x3E, 0x5B, 0x5D].contains(byte)
    }

    static func toUnicodeReferences(_ bytes: [UInt8]) -> [Int] {
        var result: [Int] = []
        var cursor = 0
        let key = "/ToUnicode"
        while let hit = find(key, in: bytes, from: cursor) {
            var i = hit + key.utf8.count
            cursor = i
            while i < bytes.count, isDelimiter(bytes[i]), bytes[i] != 0x2F { i += 1 }
            var digits = ""
            while i < bytes.count, (0x30...0x39).contains(bytes[i]) {
                digits.append(Character(Unicode.Scalar(bytes[i])))
                i += 1
            }
            if let number = Int(digits) { result.append(number) }
        }
        return result
    }

    /// The decoded content of the latest definition of object `number`.
    static func streamContent(of number: Int, in bytes: [UInt8]) -> [UInt8]? {
        let header = "\(number) 0 obj"
        var cursor = bytes.count
        var start: Int?
        while cursor > 0, let hit = find(header, in: bytes, before: cursor, backwards: true) {
            if hit == 0 || isDelimiter(bytes[hit - 1]) {
                start = hit
                break
            }
            cursor = hit
        }
        guard let start, let streamKeyword = find("stream", in: bytes, from: start),
              let dictionaryEnd = find("endobj", in: bytes, from: start), streamKeyword < dictionaryEnd else { return nil }
        let dictionary = String(decoding: bytes[start..<streamKeyword], as: UTF8.self)
        var dataStart = streamKeyword + 6
        if dataStart < bytes.count, bytes[dataStart] == 0x0D { dataStart += 1 }
        if dataStart < bytes.count, bytes[dataStart] == 0x0A { dataStart += 1 }
        guard var dataEnd = find("endstream", in: bytes, from: dataStart) else { return nil }
        if let length = directLength(dictionary), dataStart + length <= bytes.count { dataEnd = dataStart + length }
        while dataEnd > dataStart, bytes[dataEnd - 1] == 0x0A || bytes[dataEnd - 1] == 0x0D { dataEnd -= 1 }
        let raw = Array(bytes[dataStart..<dataEnd])
        if dictionary.contains("/FlateDecode") {
            guard raw.count > 6, let inflated = try? (Data(raw.dropFirst(2)) as NSData).decompressed(using: .zlib) else { return nil }
            return [UInt8](inflated as Data)
        }
        guard !dictionary.contains("/Filter") else { return nil }
        return raw
    }

    private static func directLength(_ dictionary: String) -> Int? {
        guard let range = dictionary.range(of: "/Length") else { return nil }
        let rest = dictionary[range.upperBound...].trimmingCharacters(in: .whitespaces)
        let parts = rest.split(whereSeparator: { $0.isWhitespace || $0 == "/" || $0 == ">" }).prefix(3)
        guard let first = parts.first, let value = Int(first) else { return nil }
        // "12 0 R" is an indirect reference: not a direct length.
        if parts.count == 3, parts[parts.index(parts.startIndex, offsetBy: 2)] == "R" { return nil }
        return value
    }

    static func lastTrailer(_ bytes: [UInt8]) -> (entries: String, startxref: Int)? {
        guard let startxrefKeyword = find("startxref", in: bytes, backwards: true) else { return nil }
        var i = startxrefKeyword + 9
        while i < bytes.count, isDelimiter(bytes[i]) { i += 1 }
        var digits = ""
        while i < bytes.count, (0x30...0x39).contains(bytes[i]) {
            digits.append(Character(Unicode.Scalar(bytes[i])))
            i += 1
        }
        guard let offset = Int(digits), offset < bytes.count,
              find("xref", in: bytes, from: offset).map({ $0 == offset }) == true,
              let trailer = find("trailer", in: bytes, backwards: true), trailer > offset,
              let open = find("<<", in: bytes, from: trailer), let close = find(">>", in: bytes, from: open) else { return nil }
        let dictionary = String(decoding: bytes[(open + 2)..<close], as: UTF8.self)
        var entries: [String] = []
        for key in ["/Size", "/Root", "/Info"] {
            guard let range = dictionary.range(of: key) else { continue }
            let rest = dictionary[range.upperBound...]
            let tokens = rest.split(whereSeparator: \.isWhitespace).prefix(3)
            if key == "/Size", let size = tokens.first {
                entries.append("/Size \(size)")
            } else if tokens.count == 3 {
                entries.append("\(key) \(tokens.joined(separator: " "))")
            }
        }
        if let id = dictionary.range(of: "/ID"), let end = dictionary[id.upperBound...].firstIndex(of: "]") {
            entries.append(String(dictionary[id.lowerBound...end]))
        }
        guard entries.contains(where: { $0.hasPrefix("/Size") }), entries.contains(where: { $0.hasPrefix("/Root") }) else {
            return nil
        }
        return (entries.joined(separator: " "), offset)
    }
}
