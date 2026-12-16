enum ProofreadPagination {
    static func pdfPage(for source: Int, ranges: [ClosedRange<Int>]) -> Int {
        ranges.indices.contains(source) ? ranges[source].lowerBound - 1 : source
    }

    static func sourcePage(for pdf: Int, ranges: [ClosedRange<Int>], count: Int) -> Int? {
        let source = ranges.firstIndex { $0.contains(pdf + 1) } ?? pdf
        return (0..<count).contains(source) ? source : nil
    }

    static func turn(_ source: Int, by direction: Int, count: Int) -> Int {
        min(max(0, source + direction), max(0, count - 1))
    }
}
