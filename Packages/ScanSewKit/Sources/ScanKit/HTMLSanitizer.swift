import Foundation

/// A small allow-list HTML pipeline for model output: tokenize → tree → sanitize → serialize.
///
/// The output never contains scripts, frames, plugins, forms, media, event handlers, links or
/// any URL. Images survive only as `<img data-crop="x,y,w,h">` whose pixels the app crops from the
/// local scan at render time. CSS is reduced to plain declarations without `url()`, `@import`,
/// `@font-face`, escapes or expressions. The renderer additionally disables page JavaScript,
/// blocks every network scheme and pins a strict Content-Security-Policy.
public enum HTMLSanitizer {
    // MARK: Tree

    public indirect enum Node: Equatable, Sendable {
        case element(Element)
        case text(String)
    }

    public struct Element: Equatable, Sendable {
        public var name: String
        public var attributes: [Attribute]
        public var children: [Node]

        public func attribute(_ name: String) -> String? { attributes.first { $0.name == name }?.value }

        public mutating func set(_ name: String, _ value: String?) {
            attributes.removeAll { $0.name == name }
            if let value { attributes.append(Attribute(name: name, value: value)) }
        }
    }

    public struct Attribute: Equatable, Sendable {
        public var name: String
        public var value: String
    }

    public struct Result: Equatable, Sendable {
        public var nodes: [Node]
        public var css: String
        /// Count of removed elements, attributes and declarations (diagnostics and tests).
        public var removed: Int
    }

    // MARK: Policy

    static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"
    ]
    /// Raw text elements: their content is never parsed as markup.
    static let rawTextElements: Set<String> = [
        "script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript", "plaintext"
    ]
    /// Removed with everything inside them.
    static let droppedElements: Set<String> = [
        "script", "iframe", "object", "embed", "applet", "frame", "frameset", "noscript", "noembed", "noframes",
        "template", "svg", "math", "form", "button", "input", "select", "option", "optgroup", "textarea", "video",
        "audio", "canvas", "source", "track", "picture", "map", "area", "title", "xmp", "plaintext", "dialog",
        "portal", "slot", "meta", "link", "base", "param", "datalist", "output", "progress", "meter"
    ]
    /// Removed, keeping their children.
    static let unwrappedElements: Set<String> = [
        "html", "head", "body", "a", "font", "center", "label", "nobr", "tt", "big", "blink", "marquee", "details",
        "summary", "fieldset", "legend"
    ]
    static let allowedElements: Set<String> = [
        "article", "section", "header", "footer", "main", "aside", "nav", "div", "p", "span", "h1", "h2", "h3", "h4",
        "h5", "h6", "ol", "ul", "li", "dl", "dt", "dd", "table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption",
        "colgroup", "col", "blockquote", "cite", "q", "figure", "figcaption", "img", "br", "hr", "b", "strong", "i",
        "em", "u", "s", "small", "sup", "sub", "mark", "code", "pre", "abbr", "ruby", "rt", "rp", "time", "address",
        "del", "ins", "kbd", "samp", "var", "wbr", "dfn", "bdi", "bdo"
    ]
    static let blockElements: Set<String> = [
        "article", "section", "header", "footer", "main", "aside", "nav", "div", "p", "h1", "h2", "h3", "h4", "h5",
        "h6", "ol", "ul", "li", "dl", "dt", "dd", "table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption",
        "blockquote", "figure", "figcaption", "hr", "pre", "address"
    ]
    /// Blocks whose text a reader can proofread as one unit.
    static let segmentElements: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "td", "th", "blockquote", "figcaption", "caption", "dt", "dd",
        "pre", "address", "div", "header", "footer"
    ]
    static let globalAttributes: Set<String> = ["class", "style", "lang", "dir"]
    static let elementAttributes: [String: Set<String>] = [
        "td": ["colspan", "rowspan"], "th": ["colspan", "rowspan", "scope"], "col": ["span"], "colgroup": ["span"],
        "ol": ["start", "type", "reversed"], "li": ["value"], "img": ["alt", "data-crop"]
    ]
    public static let maxImages = 24

    // MARK: Entry points

    /// Sanitizes untrusted HTML (a fragment or a whole document) and extracts its `<style>` blocks.
    public static func sanitize(_ html: String) -> Result {
        let tokens = tokenize(html)
        var removed = 0
        var css: [String] = []
        let nodes = build(tokens, css: &css, removed: &removed)
        var images = 0
        let clean = nodes.flatMap { Self.clean($0, images: &images, removed: &removed) }
        var cssRemoved = 0
        let stylesheet = sanitizeStylesheet(css.joined(separator: "\n"), removed: &cssRemoved)
        return Result(nodes: clean, css: stylesheet, removed: removed + cssRemoved)
    }

    /// Parses HTML that this sanitizer produced earlier (or any HTML) without dropping attributes we added.
    public static func parseTrusted(_ html: String) -> [Node] {
        var css: [String] = []
        var removed = 0
        return build(tokenize(html), css: &css, removed: &removed, keepAll: true)
    }

    public static func serialize(_ nodes: [Node]) -> String {
        var output = ""
        for node in nodes { serialize(node, into: &output) }
        return output
    }

    // MARK: Tokenizer

    enum Token: Equatable {
        case start(String, [Attribute], selfClosing: Bool)
        case end(String)
        case text(String)
        case raw(String, String)
    }

    static func tokenize(_ input: String) -> [Token] {
        let s = Array(input.unicodeScalars)
        let n = s.count
        var tokens: [Token] = []
        var text = String.UnicodeScalarView()
        var i = 0

        func flush() {
            if !text.isEmpty {
                tokens.append(.text(decodeEntities(String(text))))
                text.removeAll()
            }
        }
        func isAlpha(_ c: Unicode.Scalar) -> Bool { (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") }
        func isNameChar(_ c: Unicode.Scalar) -> Bool { isAlpha(c) || (c >= "0" && c <= "9") || c == "-" || c == ":" || c == "_" }
        func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\n" || c == "\t" || c == "\r" || c == "\u{0C}" }
        func starts(_ literal: String, at index: Int) -> Bool {
            let chars = Array(literal.unicodeScalars)
            guard index + chars.count <= n else { return false }
            for (offset, c) in chars.enumerated() where String(s[index + offset]).lowercased() != String(c) { return false }
            return true
        }
        func find(_ literal: String, from index: Int) -> Int? {
            var j = index
            while j < n {
                if starts(literal, at: j) { return j }
                j += 1
            }
            return nil
        }

        while i < n {
            let c = s[i]
            guard c == "<", i + 1 < n else {
                text.append(c)
                i += 1
                continue
            }
            let next = s[i + 1]
            if starts("<!--", at: i) {
                flush()
                i = (find("-->", from: i + 4).map { $0 + 3 }) ?? n
            } else if next == "!" || next == "?" {
                flush()
                i = (find(">", from: i + 2).map { $0 + 1 }) ?? n
            } else if next == "/" {
                flush()
                var j = i + 2
                var name = String.UnicodeScalarView()
                while j < n, isNameChar(s[j]) { name.append(s[j]); j += 1 }
                i = (find(">", from: j).map { $0 + 1 }) ?? n
                if !name.isEmpty { tokens.append(.end(String(name).lowercased())) }
            } else if isAlpha(next) {
                flush()
                var j = i + 1
                var name = String.UnicodeScalarView()
                while j < n, isNameChar(s[j]) { name.append(s[j]); j += 1 }
                let tag = String(name).lowercased()
                var attributes: [Attribute] = []
                var selfClosing = false
                while j < n {
                    while j < n, isSpace(s[j]) || s[j] == "/" {
                        if s[j] == "/" { selfClosing = true }
                        j += 1
                    }
                    guard j < n else { break }
                    if s[j] == ">" { j += 1; break }
                    selfClosing = false
                    var key = String.UnicodeScalarView()
                    while j < n, !isSpace(s[j]), s[j] != "=", s[j] != ">", s[j] != "/" || key.isEmpty {
                        key.append(s[j]); j += 1
                    }
                    while j < n, isSpace(s[j]) { j += 1 }
                    var value = String.UnicodeScalarView()
                    if j < n, s[j] == "=" {
                        j += 1
                        while j < n, isSpace(s[j]) { j += 1 }
                        if j < n, s[j] == "\"" || s[j] == "'" {
                            let quote = s[j]
                            j += 1
                            while j < n, s[j] != quote { value.append(s[j]); j += 1 }
                            j += 1
                        } else {
                            while j < n, !isSpace(s[j]), s[j] != ">" { value.append(s[j]); j += 1 }
                        }
                    }
                    let attributeName = String(key).lowercased()
                    if !attributeName.isEmpty, !attributes.contains(where: { $0.name == attributeName }) {
                        attributes.append(Attribute(name: attributeName, value: decodeEntities(String(value))))
                    }
                }
                i = j
                if rawTextElements.contains(tag), !selfClosing {
                    let close = find("</\(tag)", from: i) ?? n
                    let content = String(String.UnicodeScalarView(s[i..<close]))
                    tokens.append(.raw(tag, content))
                    i = close < n ? ((find(">", from: close).map { $0 + 1 }) ?? n) : n
                } else {
                    tokens.append(.start(tag, attributes, selfClosing: selfClosing))
                }
            } else {
                text.append(c)
                i += 1
            }
        }
        flush()
        return tokens
    }

    // MARK: Tree builder

    private final class Builder {
        var name: String
        var attributes: [Attribute]
        var children: [Node] = []
        init(_ name: String, _ attributes: [Attribute]) {
            self.name = name
            self.attributes = attributes
        }
        var element: Element { Element(name: name, attributes: attributes, children: children) }
    }

    private static func build(_ tokens: [Token], css: inout [String], removed: inout Int, keepAll: Bool = false) -> [Node] {
        let root = Builder("#root", [])
        var stack: [Builder] = [root]
        var skipping: [String] = []

        func close(through index: Int) {
            while stack.count > index {
                let finished = stack.removeLast()
                stack[stack.count - 1].children.append(.element(finished.element))
            }
        }
        func closeIfOpen(_ names: Set<String>, stopAt barrier: Set<String>) {
            guard let index = stack.indices.reversed().first(where: {
                names.contains(stack[$0].name) || barrier.contains(stack[$0].name) || $0 == 0
            }), index > 0, names.contains(stack[index].name) else { return }
            close(through: index)
        }

        for token in tokens {
            if !skipping.isEmpty {
                switch token {
                case let .start(name, _, selfClosing) where name == skipping.last && !selfClosing && !voidElements.contains(name):
                    skipping.append(name)
                case let .end(name) where name == skipping.last:
                    skipping.removeLast()
                default: break
                }
                continue
            }
            switch token {
            case let .raw(name, content):
                if name == "style" { css.append(content) }
                else { removed += 1 }
            case let .text(value):
                stack[stack.count - 1].children.append(.text(value))
            case let .start(name, attributes, selfClosing):
                if !keepAll, droppedElements.contains(name) {
                    removed += 1
                    if !selfClosing, !voidElements.contains(name) { skipping.append(name) }
                    continue
                }
                if !keepAll, unwrappedElements.contains(name) { continue }
                if !keepAll, !allowedElements.contains(name) {
                    removed += 1
                    continue
                }
                // Minimal implied end tags, enough for sloppy but common model output.
                switch name {
                case "li": closeIfOpen(["li"], stopAt: ["ol", "ul"])
                case "td", "th": closeIfOpen(["td", "th"], stopAt: ["tr", "table"])
                case "tr": closeIfOpen(["tr"], stopAt: ["table", "thead", "tbody", "tfoot"])
                case "dt", "dd": closeIfOpen(["dt", "dd"], stopAt: ["dl"])
                case "thead", "tbody", "tfoot": closeIfOpen(["thead", "tbody", "tfoot"], stopAt: ["table"])
                default: break
                }
                if blockElements.contains(name), stack.last?.name == "p" { close(through: stack.count - 1) }
                if voidElements.contains(name) || selfClosing {
                    stack[stack.count - 1].children.append(.element(Element(name: name, attributes: attributes, children: [])))
                } else {
                    stack.append(Builder(name, attributes))
                }
            case let .end(name):
                guard let index = stack.indices.reversed().first(where: { $0 > 0 && stack[$0].name == name }) else { continue }
                close(through: index)
            }
        }
        close(through: 1)
        return root.children
    }

    // MARK: Sanitizer

    private static func clean(_ node: Node, images: inout Int, removed: inout Int) -> [Node] {
        switch node {
        case let .text(value):
            return [.text(value)]
        case var .element(element):
            guard allowedElements.contains(element.name) else {
                removed += 1
                return []
            }
            let permitted = globalAttributes.union(elementAttributes[element.name] ?? [])
            var attributes: [Attribute] = []
            for attribute in element.attributes {
                guard permitted.contains(attribute.name) else {
                    removed += 1
                    continue
                }
                switch attribute.name {
                case "style":
                    var dropped = 0
                    let declarations = sanitizeDeclarations(attribute.value, removed: &dropped)
                    removed += dropped
                    if !declarations.isEmpty { attributes.append(Attribute(name: "style", value: declarations)) }
                case "class":
                    let classes = attribute.value.split(whereSeparator: \.isWhitespace).filter { name in
                        name.count <= 64 && name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" } &&
                            !name.hasPrefix("ss-")
                    }
                    if !classes.isEmpty { attributes.append(Attribute(name: "class", value: classes.joined(separator: " "))) }
                case "data-crop":
                    if let crop = CropRegion(attribute: attribute.value) {
                        attributes.append(Attribute(name: "data-crop", value: crop.attribute))
                    } else {
                        removed += 1
                    }
                case "colspan", "rowspan", "span", "start", "value":
                    if let number = Int(attribute.value.trimmingCharacters(in: .whitespaces)), (0...1000).contains(number) {
                        attributes.append(Attribute(name: attribute.name, value: String(number)))
                    }
                case "dir":
                    if ["ltr", "rtl", "auto"].contains(attribute.value.lowercased()) { attributes.append(attribute) }
                default:
                    attributes.append(Attribute(name: attribute.name, value: String(attribute.value.prefix(200))))
                }
            }
            element.attributes = attributes
            if element.name == "img" {
                guard element.attribute("data-crop") != nil, images < maxImages else {
                    removed += 1
                    return []
                }
                images += 1
            }
            element.children = element.children.flatMap { clean($0, images: &images, removed: &removed) }
            return [.element(element)]
        }
    }

    // MARK: CSS

    private static let forbiddenValueFragments = [
        "url(", "expression", "javascript", "vbscript", "@import", "\\", "image-set", "binding", "behavior",
        "<", ">", "image(", "element(", "src(", "attr(", "data:", "http:", "https:", "file:", "//"
    ]
    private static let forbiddenProperties: Set<String> = [
        "behavior", "-moz-binding", "-webkit-binding", "src", "font", "mask", "mask-image", "-webkit-mask",
        "-webkit-mask-image", "list-style-image", "border-image", "border-image-source", "cursor", "content-visibility"
    ]

    static func sanitizeDeclarations(_ text: String, removed: inout Int) -> String {
        var result: [String] = []
        for raw in splitOutsideQuotes(text, separator: ";") {
            guard let colon = raw.firstIndex(of: ":") else {
                if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { removed += 1 }
                continue
            }
            let property = raw[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var value = raw[raw.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            let lowered = value.lowercased()
            guard !property.isEmpty, property.count <= 48,
                  property.unicodeScalars.allSatisfy({ ($0 >= "a" && $0 <= "z") || $0 == "-" }),
                  !forbiddenProperties.contains(property), !value.isEmpty, value.count <= 400,
                  !forbiddenValueFragments.contains(where: { lowered.contains($0) }),
                  value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                removed += 1
                continue
            }
            if property == "font-family" {
                value = fontVariable(for: lowered)
            }
            result.append("\(property):\(value)")
        }
        return result.joined(separator: ";")
    }

    static func fontVariable(for family: String) -> String {
        if ["mono", "courier", "menlo", "consolas", "code"].contains(where: family.contains) { return "var(--ss-mono)" }
        if ["sans", "hei", "黑", "pingfang", "helvetica", "arial", "yahei", "system-ui", "-apple-system", "gothic"]
            .contains(where: family.contains) { return "var(--ss-sans)" }
        return "var(--ss-serif)"
    }

    static func sanitizeStylesheet(_ text: String, removed: inout Int) -> String {
        // Comments may hide tokens across fragments; strip them first.
        var source = text
        while let open = source.range(of: "/*") {
            let close = source.range(of: "*/", range: open.upperBound..<source.endIndex)
            source.removeSubrange(open.lowerBound..<(close?.upperBound ?? source.endIndex))
        }
        if source.utf8.count > 120_000 { source = String(source.prefix(120_000)) }
        return sanitizeRules(Array(source), removed: &removed, depth: 0)
    }

    private static func sanitizeRules(_ chars: [Character], removed: inout Int, depth: Int) -> String {
        var output: [String] = []
        var i = 0
        let n = chars.count
        while i < n {
            // Prelude up to `{` or `;` (statement at-rules such as @import / @charset).
            var prelude = ""
            var quote: Character?
            while i < n {
                let c = chars[i]
                if let q = quote {
                    if c == q { quote = nil }
                } else if c == "\"" || c == "'" {
                    quote = c
                } else if c == "{" || c == ";" || c == "}" {
                    break
                }
                prelude.append(c)
                i += 1
            }
            guard i < n else {
                if !prelude.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { removed += 1 }
                break
            }
            if chars[i] == ";" || chars[i] == "}" {
                if !prelude.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { removed += 1 }
                i += 1
                continue
            }
            // Block body with balanced braces.
            i += 1
            var level = 1
            var body: [Character] = []
            quote = nil
            while i < n {
                let c = chars[i]
                if let q = quote {
                    if c == q { quote = nil }
                } else if c == "\"" || c == "'" {
                    quote = c
                } else if c == "{" {
                    level += 1
                } else if c == "}" {
                    level -= 1
                    if level == 0 { break }
                }
                body.append(c)
                i += 1
            }
            i += 1
            let selector = prelude.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowered = selector.lowercased()
            if lowered.hasPrefix("@") {
                if lowered.hasPrefix("@media"), depth == 0, isSafeSelector(String(selector.dropFirst(6))) {
                    let inner = sanitizeRules(body, removed: &removed, depth: depth + 1)
                    if !inner.isEmpty { output.append("\(selector){\(inner)}") }
                } else {
                    removed += 1
                }
                continue
            }
            guard !selector.isEmpty, isSafeSelector(selector), !body.contains("{") else {
                removed += 1
                continue
            }
            let declarations = sanitizeDeclarations(String(body), removed: &removed)
            if !declarations.isEmpty { output.append("\(selector){\(declarations)}") }
        }
        return output.joined(separator: "\n")
    }

    private static func isSafeSelector(_ selector: String) -> Bool {
        let lowered = selector.lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " \n\t_-.#:>+~*,()[]=\"'^$|%"))
        return selector.count <= 400 && selector.unicodeScalars.allSatisfy { allowed.contains($0) } &&
            !forbiddenValueFragments.contains(where: { lowered.contains($0) }) && !lowered.contains("#ss-")
    }

    private static func splitOutsideQuotes(_ text: String, separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        var parens = 0
        for c in text {
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "(" {
                parens += 1
            } else if c == ")" {
                parens = max(0, parens - 1)
            } else if c == separator, parens == 0 {
                parts.append(current)
                current = ""
                continue
            }
            current.append(c)
        }
        parts.append(current)
        return parts
    }

    // MARK: Serialization

    private static func serialize(_ node: Node, into output: inout String) {
        switch node {
        case let .text(value):
            output += escapeText(value)
        case let .element(element):
            output += "<" + element.name
            for attribute in element.attributes {
                output += " \(attribute.name)=\"\(escapeAttribute(attribute.value))\""
            }
            output += ">"
            guard !voidElements.contains(element.name) else { return }
            for child in element.children { serialize(child, into: &output) }
            output += "</\(element.name)>"
        }
    }

    static func escapeText(_ value: String) -> String {
        var output = ""
        output.reserveCapacity(value.utf8.count)
        for c in value.unicodeScalars {
            switch c {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\u{0}": continue
            default: output.unicodeScalars.append(c)
            }
        }
        return output
    }

    static func escapeAttribute(_ value: String) -> String {
        escapeText(value).replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }

    // MARK: Entities

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "middot": "·",
        "hellip": "…", "mdash": "—", "ndash": "–", "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’",
        "copy": "©", "reg": "®", "trade": "™", "times": "×", "divide": "÷", "deg": "°", "sect": "§", "para": "¶",
        "bull": "•", "laquo": "«", "raquo": "»", "emsp": "\u{2003}", "ensp": "\u{2002}", "thinsp": "\u{2009}",
        "shy": "\u{00AD}", "plusmn": "±", "frac12": "½", "frac14": "¼", "frac34": "¾", "le": "≤", "ge": "≥",
        "ne": "≠", "minus": "−", "prime": "′", "Prime": "″", "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓",
        "zwj": "\u{200D}", "zwnj": "\u{200C}"
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var output = ""
        var index = text.startIndex
        while index < text.endIndex {
            let c = text[index]
            guard c == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") else {
                output.append(c)
                index = text.index(after: index)
                continue
            }
            let name = text[text.index(after: index)..<semicolon]
            var decoded: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                decoded = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if name.hasPrefix("#") {
                decoded = UInt32(name.dropFirst(1)).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                decoded = namedEntities[String(name)]
            }
            if let decoded, decoded != "\u{0}" {
                output += decoded
                index = text.index(after: semicolon)
            } else {
                output.append(c)
                index = text.index(after: index)
            }
        }
        return output
    }
}

/// A rectangle in unit coordinates with a top-left origin, as written by the model: `x,y,w,h`.
public struct CropRegion: Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init?(attribute: String) {
        let values = attribute.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { Double($0) }
        guard values.count == 4 else { return nil }
        self.init(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    public init?(x: Double, y: Double, width: Double, height: Double) {
        guard [x, y, width, height].allSatisfy(\.isFinite), x >= -0.001, y >= -0.001, width >= 0.01, height >= 0.01,
              x + width <= 1.001, y + height <= 1.001 else { return nil }
        self.x = min(max(x, 0), 1)
        self.y = min(max(y, 0), 1)
        self.width = min(width, 1 - self.x)
        self.height = min(height, 1 - self.y)
    }

    public var attribute: String {
        [x, y, width, height].map { String(format: "%.4f", $0) }.joined(separator: ",")
    }
}
