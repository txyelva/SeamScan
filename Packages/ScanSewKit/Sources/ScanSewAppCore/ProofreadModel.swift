import Observation
import ScanKit

@Observable
public final class ProofreadModel {
    public private(set) var pages: [AIRestoredPage?]
    public var index: Int
    public private(set) var changed = false

    public init(pages: [AIRestoredPage?], index: Int) {
        self.pages = pages
        let editable = pages.indices.filter { pages[$0]?.isArtwork != true && pages[$0] != nil }
        self.index = pages.indices.contains(index) && pages[index]?.isArtwork == true
            ? (editable.first { $0 > index } ?? editable.last ?? index) : index
    }

    public var firstInvalidPage: Int? {
        pages.firstIndex { page in
            page?.html == nil && page?.replica?.lines.contains { !$0.accepts($0.text) } == true
        }
    }

    public func replaceSegment(_ id: Int, with text: String, on index: Int) {
        guard pages.indices.contains(index), let current = pages[index]?.html,
              let edited = try? current.replacing([id: text]), edited != current else { return }
        pages[index]?.html = edited
        changed = true
    }

    public func replaceLine(_ row: Int, with text: String, on index: Int) {
        guard pages.indices.contains(index), let lines = pages[index]?.replica?.lines,
              lines.indices.contains(row), lines[row].text != text else { return }
        pages[index]?.replica?.lines[row].text = text
        changed = true
    }
}
