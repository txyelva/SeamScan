import CoreGraphics
import CoreText
import Foundation
import SharedKit

public enum ReplicaPDFExporter {
    public struct Placement: Sendable, Equatable {
        public let frame: CGRect
        public let fontSize: CGFloat
        public let alignment: ReplicaPage.Alignment
        let body: Bool
        var headerFragment = false
    }

    /// Computes frames from the OCR only. Appearance and corrected text cannot repaginate or move the frames.
    public static func placements(for page: ReplicaPage, canvas: CGSize) -> [Placement] {
        let scale = CGAffineTransform(scaleX: canvas.width, y: canvas.height)
        let boxes = page.lines.map { $0.box.applying(scale) }
        let candidates = boxes.indices.filter {
            boxes[$0].width > canvas.width * 0.35 && page.lines[$0].original.count >= 12
        }
        guard let margins = BodyMargins(boxes: boxes, candidates: candidates, canvas: canvas) else {
            return boxes.map { Placement(frame: $0, fontSize: $0.height * 1.14, alignment: .original, body: false) }
        }
        let left = margins.left.x
        let right = margins.right.x
        let width = right - left
        let center = (left + right) / 2
        let inkHeight = margins.lineHeight
        let representative = candidates.filter { boxes[$0].width > width * 0.86 }
        let em = percentile(representative.map { width / units(page.lines[$0].original) }, 0.5)
        let bodySize = min(inkHeight * 1.43, max(inkHeight * 0.87, em))

        var placements = boxes.enumerated().map { index, box in
            let dy = box.midY - margins.centerY
            let start = box.minX - margins.left.slope * dy
            let end = box.maxX - margins.right.slope * dy
            let centered = abs((start + end) / 2 - center) <= width * 0.12
            let dx = start - left
            let body = box.height > inkHeight * 0.65 && box.height < inkHeight * 1.36 &&
                box.midY >= margins.minY - inkHeight * 5 && box.midY <= margins.maxY + inkHeight * 2 &&
                dx >= -bodySize && dx <= bodySize * 2.8 && end <= right + bodySize &&
                (box.width >= bodySize * 2.5 || abs(dx) < bodySize * 0.75)
            if body {
                let indented = dx >= bodySize * 1.2
                let x = left + (indented ? bodySize * 2 : 0)
                let full = abs(end - right) <= bodySize * 1.22 && box.width >= width * 0.68
                let alignment: ReplicaPage.Alignment = full ? (indented ? .indent : .full) : .original
                return Placement(frame: CGRect(x: x, y: box.minY, width: right - x, height: box.height),
                                 fontSize: bodySize, alignment: alignment, body: true)
            }
            let alignment: ReplicaPage.Alignment = centered ? .center : ((start + end) / 2 < center ? .original : .right)
            return Placement(frame: CGRect(x: left, y: box.minY, width: width, height: box.height),
                             fontSize: box.height * 1.14, alignment: alignment, body: false)
        }
        // Vision can report a running header and its page number as separate
        // boxes on the same row. Anchor the row once, keeping each fragment.
        var index = 0
        while index + 1 < boxes.count {
            let row = boxes[index]
            guard !placements[index].body else {
                index += 1
                continue
            }
            var end = index + 1
            while end < boxes.count, !placements[end].body,
                  min(row.maxY, boxes[end].maxY) - max(row.minY, boxes[end].minY) >
                    min(row.height, boxes[end].height) * 0.35,
                  abs(row.midY - boxes[end].midY) < max(row.height, boxes[end].height) * 0.55 {
                end += 1
            }
            let fragments = (index..<end).sorted { boxes[$0].minX < boxes[$1].minX }
            if fragments.count > 1, let first = fragments.first {
                let origin = boxes[first].minX
                let extent = fragments.reduce(origin) { max($0, boxes[$1].maxX) } - origin
                let gap = inkHeight * 0.35
                let separated = zip(fragments, fragments.dropFirst()).allSatisfy {
                    boxes[$1].minX - boxes[$0].minX >= gap + 1
                }
                if extent <= width, separated {
                    let midpoint = origin + extent / 2
                    let x = abs(midpoint - center) <= width * 0.12 ? center - extent / 2 : (midpoint < center ? left : right - extent)
                    for (offset, fragment) in fragments.enumerated() {
                        let original = boxes[fragment]
                        let nextX = offset + 1 < fragments.count ? boxes[fragments[offset + 1]].minX - gap : original.maxX
                        let frame = CGRect(x: x + (original.minX - origin), y: row.minY,
                                           width: max(1, nextX - original.minX), height: row.height)
                        placements[fragment] = Placement(frame: frame, fontSize: placements[fragment].fontSize,
                                                         alignment: .original, body: false, headerFragment: true)
                    }
                }
            }
            index = end
        }
        return placements
    }

    /// One call to beginPDFPage per input, with the scan’s aspect ratio.
    @discardableResult
    public static func write(to url: URL, pageCount: Int, appearance: ReflowStyle.Paper = .warm,
                             pageAt: (Int) throws -> (ReplicaPage, CGImage)) throws -> [ClosedRange<Int>] {
        guard pageCount > 0 else { throw ScanError.exportFailed }
        let temp = url.deletingLastPathComponent().appending(path: ".replica-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let sink = CGDataConsumer(url: temp as CFURL), let ctx = CGContext(consumer: sink, mediaBox: nil, nil) else {
            throw ScanError.exportFailed
        }
        var plans: [[Placement]] = []
        for index in 0..<pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                let (page, image) = try pageAt(index)
                plans.append(try fittedPlacements(for: page, canvas: canvas(for: image), appearance: appearance))
            }
        }
        var start = 0
        while start < plans.count {
            guard let first = plans[start].first(where: \.body)?.fontSize else {
                start += 1
                continue
            }
            var end = start + 1
            var size = first
            var largest = first
            while end < plans.count, let next = plans[end].first(where: \.body)?.fontSize,
                  max(largest, next) <= min(size, next) * 1.15 {
                size = min(size, next)
                largest = max(largest, next)
                end += 1
            }
            for index in start..<end { plans[index] = locking(plans[index], to: size) }
            start = end
        }
        for index in 0..<pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                let (page, image) = try pageAt(index)
                let size = canvas(for: image)
                let rect = CGRect(origin: .zero, size: size)
                let mediaBox = withUnsafeBytes(of: rect) { Data($0) }
                ctx.beginPDFPage([kCGPDFContextMediaBox: mediaBox] as CFDictionary)
                defer { ctx.endPDFPage() }
                try draw(page, image: image, rect: rect, frames: plans[index], appearance: appearance, ctx: ctx)
            }
        }
        ctx.closePDF()
        try Task.checkCancellation()
        try temp.withUnsafeFileSystemRepresentation { from in
            try url.withUnsafeFileSystemRepresentation { to in
                guard let from, let to, rename(from, to) == 0 else { throw ScanError.exportFailed }
            }
        }
        return (1...pageCount).map { $0...$0 }
    }

    static func canvas(for image: CGImage) -> CGSize {
        #if os(macOS)
        if abs(CGFloat(image.width) / CGFloat(image.height) - 0.75) <= 0.002 {
            return CGSize(width: 393, height: 524.4)
        }
        #endif
        let scale = 524.4 / CGFloat(max(image.width, image.height))
        return CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
    }

    static func fittedPlacements(for page: ReplicaPage, canvas: CGSize, appearance: ReflowStyle.Paper) throws -> [Placement] {
        let frames = placements(for: page, canvas: canvas)
        guard var size = frames.first(where: \.body)?.fontSize else { return frames }
        for (line, frame) in zip(page.lines, frames) where frame.body {
            let vector = try typeset(line.text, appearance: appearance, size: 1,
                                     bold: line.bold ?? false, width: 0, justified: false)
            let units = CTLineGetTypographicBounds(vector, nil, nil, nil)
            if units > 0 { size = min(size, frame.frame.width / units) }
        }
        return locking(frames, to: size)
    }

    private static func locking(_ frames: [Placement], to size: CGFloat) -> [Placement] {
        frames.map {
            guard $0.body else { return $0 }
            return Placement(frame: $0.frame, fontSize: size, alignment: $0.alignment, body: true)
        }
    }

    private static func draw(_ page: ReplicaPage, image: CGImage, rect: CGRect, frames: [Placement],
                             appearance: ReflowStyle.Paper, ctx: CGContext) throws {
        let paper = appearance == .warm
            ? CGColor(red: 0.985, green: 0.974, blue: 0.945, alpha: 1) : CGColor(gray: 1, alpha: 1)
        ctx.setFillColor(paper)
        ctx.fill(rect)
        if page.lines.isEmpty || isFullBleedArtwork(image, page: page, frames: frames) {
            ctx.draw(image, in: rect)
            return
        }
        let marked = (page.illustrations + page.formulas).map(\.imageRect)
        let detected = marked.isEmpty ? interiorArtwork(image, page: page, frames: frames, canvas: rect.size) : []
        for region in marked + detected {
            let pixels = region.applying(.init(scaleX: CGFloat(image.width), y: CGFloat(image.height)))
            let crop = CGRect(x: pixels.minX, y: CGFloat(image.height) - pixels.maxY,
                              width: pixels.width, height: pixels.height).integral
            if let artwork = image.cropping(to: crop) {
                let target = CGRect(x: crop.minX, y: CGFloat(image.height) - crop.maxY,
                                    width: crop.width, height: crop.height)
                    .applying(.init(scaleX: rect.width / CGFloat(image.width), y: rect.height / CGFloat(image.height)))
                ctx.draw(artwork, in: target)
            }
        }
        let color = CGColor(gray: 0.13, alpha: 1)
        let bodyHeight = percentile(frames.filter(\.body).map(\.frame.height), 0.5)
        for (line, item) in zip(page.lines, frames) {
            try Task.checkCancellation()
            let field = item.frame
            let centeredHeading = !item.body && bodyHeight > 0 && item.alignment == .center && field.midY > rect.height * 0.67 &&
                abs(field.midX - rect.midX) < rect.width * 0.10 && line.original.count <= 18 &&
                field.height >= bodyHeight * 0.93
            let heavy = line.bold ?? centeredHeading
            let fill = item.alignment == .full || item.alignment == .indent
            let anchor = (item.body || item.headerFragment) ? item.alignment : (line.alignment ?? item.alignment)
            let vector = try typeset(line.text, appearance: appearance, size: item.fontSize,
                                     bold: heavy, width: field.width, justified: fill, color: color, locksSize: item.body)
            let ink = CTLineGetBoundsWithOptions(vector, .useGlyphPathBounds)
            let used = CTLineGetTypographicBounds(vector, nil, nil, nil)
            let offset = anchor == .right ? field.width - used : (anchor == .center ? (field.width - used) / 2 : 0)
            let baseline = field.midY - (ink.isEmpty ? 0 : ink.midY)
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: field.minX + offset, y: baseline)
            CTLineDraw(vector, ctx)
            ctx.restoreGState()
        }
        ctx.setStrokeColor(CGColor(gray: 0.23, alpha: 1))
        ctx.setLineWidth(0.52)
        for rule in page.rules where rule.isValid {
            ctx.move(to: .init(x: rule.x1 * rect.width, y: (1 - rule.y1) * rect.height))
            ctx.addLine(to: .init(x: rule.x2 * rect.width, y: (1 - rule.y2) * rect.height))
        }
        ctx.strokePath()
    }

    /// Dense, two-dimensional components between physical text rows can be figures.
    /// Reject anything that touches the search perimeter or intersects recognized ink.
    private static func interiorArtwork(_ image: CGImage, page: ReplicaPage,
                                        frames: [Placement], canvas: CGSize) -> [CGRect] {
        let body = frames.filter(\.body)
        guard let first = body.first, body.count >= 3, let raster = PageRaster(image, maxLongSide: 400) else { return [] }
        let left = max(0.14, first.frame.minX / canvas.width)
        let right = min(0.86, first.frame.maxX / canvas.width)
        let tile = 8
        let columns = raster.width / tile, rows = raster.height / tile
        guard columns > 2, rows > 2 else { return [] }
        let text = page.lines.map { $0.box.insetBy(dx: -0.003, dy: -0.004) }
        func box(_ x: Int, _ y: Int) -> CGRect {
            CGRect(x: Double(x * tile) / Double(raster.width), y: 1 - Double((y + 1) * tile) / Double(raster.height),
                   width: Double(tile) / Double(raster.width), height: Double(tile) / Double(raster.height))
        }
        var active: Set<Int> = []
        for y in 0..<rows {
            for x in 0..<columns {
                let bounds = box(x, y)
                guard bounds.minX > left, bounds.maxX < right, bounds.minY > 0.14, bounds.maxY < 0.86,
                      !text.contains(where: { $0.intersects(bounds) }) else { continue }
                var ink = 0
                for py in (y * tile)..<((y + 1) * tile) {
                    for px in (x * tile)..<((x + 1) * tile) {
                        let i = (py * raster.width + px) * 4
                        if min(raster.pixels[i], raster.pixels[i + 1], raster.pixels[i + 2]) < 140 { ink += 1 }
                    }
                }
                if ink >= tile * tile / 4 { active.insert(y * columns + x) }
            }
        }
        var results: [CGRect] = []
        while let seed = active.popFirst() {
            var queue = [seed]
            var cursor = 0
            var bounds = CGRect.null
            while cursor < queue.count {
                let i = queue[cursor]
                cursor += 1
                bounds = bounds.union(box(i % columns, i / columns))
                for neighbor in [i - 1, i + 1, i - columns, i + columns] {
                    if active.remove(neighbor) != nil { queue.append(neighbor) }
                }
            }
            guard queue.count >= 14, bounds.width >= 0.075, bounds.height >= 0.065,
                  bounds.minX - left > 0.02, right - bounds.maxX > 0.02,
                  bounds.minY > 0.16, bounds.maxY < 0.84,
                  !text.contains(where: { $0.intersects(bounds) }) else { continue }
            results.append(bounds)
        }
        return results.sorted { $0.minY > $1.minY }
    }

    static func isFullBleedArtwork(_ image: CGImage, page: ReplicaPage, frames: [Placement]) -> Bool {
        guard frames.count(where: \.body) < 8 else { return false }
        guard let sample = PageRaster(image, maxLongSide: 100) else { return false }
        var colored = 0, dark = 0, light = 0
        for index in stride(from: 0, to: sample.pixels.count, by: 4) {
            let r = Int(sample.pixels[index]), g = Int(sample.pixels[index + 1]), b = Int(sample.pixels[index + 2])
            if max(r, g, b) - min(r, g, b) > 42 { colored += 1 }
            if max(r, g, b) < 170 { dark += 1 }
            if min(r, g, b) > 190 { light += 1 }
        }
        let area = sample.width * sample.height
        return colored * 100 >= area * 32 || (page.lines.isEmpty && dark * 100 >= area * 55 && light * 100 >= area * 8)
    }

    private static func units(_ text: String) -> CGFloat {
        max(1, text.reduce(CGFloat.zero) { $0 + ($1.isASCII ? ($1.isWhitespace ? 0.33 : 0.56) : 1) })
    }

    private static func percentile(_ values: [CGFloat], _ rate: CGFloat) -> CGFloat {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[Int((CGFloat(sorted.count - 1) * rate).rounded())]
    }

    // The text matrix is always identity. Fit changes the point size uniformly,
    // while justification changes spacing between glyphs.
    static func typeset(_ text: String, appearance: ReflowStyle.Paper, size: CGFloat,
                                bold: Bool, width: CGFloat, justified: Bool,
                                color: CGColor = CGColor(gray: 0, alpha: 1), locksSize: Bool = false) throws -> CTLine {
        func shape(size: CGFloat, spacing: CGFloat = 0) throws -> CTLine {
            let font = try ReplicaTypeface.make(appearance: appearance, size: size, bold: bold)
            let attributed = NSMutableAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                NSAttributedString.Key(kCTLanguageAttributeName as String): "zh-Hans"
            ])
            if spacing != 0, let last = text.indices.last {
                attributed.addAttribute(NSAttributedString.Key(kCTKernAttributeName as String),
                                        value: spacing, range: NSRange(text.startIndex..<last, in: text))
            }
            return CTLineCreateWithAttributedString(attributed)
        }
        var pointSize = locksSize ? size : max(1, size)
        var vector = try shape(size: pointSize)
        var natural = CTLineGetTypographicBounds(vector, nil, nil, nil)
        guard width > 0, natural > 0 else { return vector }
        let gaps = text.count - 1
        let allowance = justified ? CGFloat(max(0, gaps)) * pointSize * 0.06 : 0
        if !locksSize, natural > width + allowance {
            pointSize *= width / natural
            vector = try shape(size: pointSize)
            natural = CTLineGetTypographicBounds(vector, nil, nil, nil)
        }
        // A loose OCR box can be several times wider than the text it contains.
        // Leave that text readable and searchable instead of separating its words across the page.
        guard justified, gaps > 0, natural >= width * 0.75 else { return vector }
        if natural < width, let aligned = CTLineCreateJustifiedLine(vector, 1, width),
           abs(CTLineGetTypographicBounds(aligned, nil, nil, nil) - width) < 0.05 {
            return aligned
        }
        let spacing = (width - natural) / CGFloat(gaps)
        let tracked = try shape(size: pointSize, spacing: spacing)
        let delta = width - CTLineGetTypographicBounds(tracked, nil, nil, nil)
        guard abs(delta) > 0.05 else { return tracked }
        return try shape(size: pointSize, spacing: spacing + delta / CGFloat(gaps))
    }
}
