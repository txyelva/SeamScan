#if os(macOS) && DEBUG
import CryptoKit
import Foundation

struct GoldenSet: Decodable {
    let version: Int
    let pages: [GoldenPage]
    let cases: [GoldenCase]

    static func load() throws -> (GoldenSet, String) {
        guard let url = Bundle.module.url(forResource: "golden-set", withExtension: "json",
                                          subdirectory: "Fixtures") else {
            throw EvalError("缺少 Golden Set 资源")
        }
        let data = try Data(contentsOf: url)
        let set = try JSONDecoder().decode(Self.self, from: data)
        guard set.version == 1, !set.cases.isEmpty,
              Set(set.pages.map(\.id)).count == set.pages.count,
              Set(set.cases.map(\.id)).count == set.cases.count else {
            throw EvalError("Golden Set 版本、样本数量或 ID 无效")
        }
        let ids = Set(set.pages.map(\.id))
        for sample in set.cases {
            let count = sample.pages.count
            guard !sample.id.isEmpty, count == Set(sample.pages).count,
                  sample.pages.allSatisfy(ids.contains),
                  sample.kind == .partial ? count == 3 : count == (sample.kind == .book ? 4 : 1) else {
                throw EvalError("样本 \(sample.id) 的页清单无效")
            }
        }
        for page in set.pages {
            guard !page.id.isEmpty, !page.title.isEmpty,
                  page.text.allSatisfy({ !$0.isEmpty }), page.tags.values.allSatisfy({ $0 > 0 }),
                  page.width > 0, page.height > 0, page.width <= 1600, page.height <= 1600,
                  !page.text.isEmpty || (page.reply.isEmpty && page.tags.isEmpty && page.anchors.isEmpty),
                  page.anchors.allSatisfy({ anchor in
                      page.text.contains(anchor.text) && (anchor.region.map {
                          $0.count == 4 && $0.allSatisfy { (0...1).contains($0) } && $0[0] < $0[2] && $0[1] < $0[3]
                      } ?? true)
                  }) else { throw EvalError("页 \(page.id) 的真值无效") }
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return (set, hash)
    }
}

struct GoldenCase: Decodable, Sendable {
    enum Kind: String, Decodable, Sendable {
        case quality, book, blankScan, emptyReply, incomplete, timeout, rateLimit, partial, cache
        var live: Bool { self == .quality || self == .book }
    }

    let id: String
    let title: String
    let kind: Kind
    let pages: [String]
}

struct GoldenPage: Decodable, Sendable {
    struct Anchor: Decodable, Sendable {
        let text: String
        // Fractions of the page, with the same bottom-left origin as PDFKit.
        let region: [Double]?
    }

    let id: String
    let title: String
    let reply: String
    let sourceHTML: String?
    let text: [String]
    let tags: [String: Int]
    let width: Int
    let height: Int
    let anchors: [Anchor]
    let forbiddenText: [String]
    let bookTypography: Bool?
    let requiresCropImage: Bool?
    let mustShrink: Bool?
}

struct EvalError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
#endif
