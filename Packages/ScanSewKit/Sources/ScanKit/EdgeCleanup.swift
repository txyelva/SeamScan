import CoreGraphics

/// Removes clear obstructions along the outside of a corrected, color page.
public struct EdgeCleanup: Sendable {
    public struct Result: Sendable {
        public let image: CGImage
        public let needsRetake: Bool
    }

    public init() {}

    public func apply(to image: CGImage) throws -> Result {
        guard image.width >= 25, image.height >= 25 else {
            return Result(image: image, needsRetake: false)
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else {
            throw ScanError.processingFailed
        }
        defer { withExtendedLifetime(context) {} }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bitmap = Bitmap(
            bytes: data.assumingMemoryBound(to: UInt8.self), stride: context.bytesPerRow,
            width: image.width, height: image.height
        )
        guard let paper = bitmap.paperColor() else { return Result(image: image, needsRetake: false) }

        let strips = try Edge.allCases.map { edge in
            try Task.checkCancellation()
            return (edge, bitmap.stripDepth(at: edge, paper: paper))
        }
        for (edge, depth) in strips {
            for inset in 0..<depth {
                for offset in 0..<edge.length(in: bitmap) {
                    let point = edge.point(in: bitmap, inset: inset, offset: offset)
                    if bitmap.pixel(x: point.x, y: point.y).isOpaque {
                        bitmap.setPaper(paper, x: point.x, y: point.y)
                    }
                }
            }
        }

        var changed = strips.contains { $0.1 > 0 }
        var needsRetake = false
        var visited: [Bool] = []
        for (edge, depth) in strips {
            try Task.checkCancellation()
            for offset in 0..<edge.length(in: bitmap) {
                guard let point = bitmap.skinSeed(at: edge, after: depth, offset: offset, paper: paper) else { continue }
                if visited.isEmpty { visited = [Bool](repeating: false, count: bitmap.width * bitmap.height) }
                let result = bitmap.cleanConnectedSkin(from: point, paper: paper, visited: &visited)
                changed = changed || result.changed
                needsRetake = needsRetake || result.needsRetake
            }
        }
        guard changed else { return Result(image: image, needsRetake: needsRetake) }
        guard let output = context.makeImage() else { throw ScanError.processingFailed }
        return Result(image: output, needsRetake: needsRetake)
    }

    /// Repair isolated marks outside the body. A strong book-edge stripe can
    /// identify the physical edge when a saved scan already has a white frame.
    static func isolatedBands(in f: PageFeatures, fill: inout [Bool]) {
        let w = f.width, h = f.height
        let bodyRows = (h / 24..<(h - h / 24)).filter { y in
            var ink = 0, strokes = 0
            var previous = false
            for x in w / 5..<(w - w / 5) {
                let current = f.ink[y * w + x]
                if current {
                    ink += 1
                    if !previous { strokes += 1 }
                }
                previous = current
            }
            return ink >= w / 13 && strokes >= 8
        }
        guard bodyRows.count > h / 30, let first = bodyRows.first, let last = bodyRows.last,
              last - first > h / 6 else { return }
        // The line block includes room for a short paragraph ending after the
        // last full row. A dark printed row must never extend the search band.
        let textPadding = max(3, h / 100)
        for side in [PageEdge.Side.left, .right, .top, .bottom] {
            let length = PageEdge.length(side, width: w, height: h)
            let across = PageEdge.across(side, width: w, height: h)
            func index(_ offset: Int, _ depth: Int) -> Int {
                let p = PageEdge.point(side, t: offset, depth: depth, width: w, height: h)
                return p.y * w + p.x
            }
            let base = across * 14 / 100
            let central = length / 20..<(length - length / 20)
            let edge = (0..<base).first { depth in
                central.count { offset in
                    let i = index(offset, depth)
                    return f.valid[i] && (f.ink[i] || f.lum[i] < 0.94 * f.localPaper[i])
                } > length / 6
            }
            let outsideText = switch side {
            case .top: first - textPadding
            case .bottom: h - last - textPadding
            case .left, .right: across
            }
            let limit = min(outsideText, across * 22 / 100, (edge ?? 0) + base)
            let gap = max(2, across / 220)
            guard limit > gap else { continue }
            var marked = [Bool](repeating: false, count: limit * length)
            for offset in 0..<length {
                for depth in 0..<limit {
                    let i = index(offset, depth)
                    marked[offset * limit + depth] = f.valid[i] && !fill[i] &&
                        (!f.paperish[i] || f.lum[i] < 0.93 * f.localPaper[i])
                }
            }
            for seed in marked.indices where marked[seed] {
                var queue = [seed]
                marked[seed] = false
                var head = 0, redInk = 0
                var near = seed % limit, far = near, start = seed / limit, end = start
                while head < queue.count {
                    let entry = queue[head]
                    head += 1
                    let offset = entry / limit, depth = entry % limit
                    let i = index(offset, depth) * 4
                    let r = Int(f.raster.pixels[i]), g = Int(f.raster.pixels[i + 1]), b = Int(f.raster.pixels[i + 2])
                    if r >= 120, max(g, b) < 110, r - max(g, b) >= 70, abs(g - b) < 22 { redInk += 1 }
                    near = min(near, depth)
                    far = max(far, depth)
                    start = min(start, offset)
                    end = max(end, offset)
                    for y in max(0, offset - 1)...min(length - 1, offset + 1) {
                        for x in max(0, depth - 1)...min(limit - 1, depth + 1) {
                            let next = y * limit + x
                            if marked[next] {
                                marked[next] = false
                                queue.append(next)
                            }
                        }
                    }
                }
                let span = end - start + 1, thickness = far - near + 1
                let sideStripe = span >= length / 22 && span >= thickness * 3
                let rectangularInk = queue.count * 10 > span * thickness * 8 &&
                    span * 3 >= thickness * 2 && thickness * 3 >= span * 2
                let cornerOrFinger = !rectangularInk && span >= length / 38 && thickness >= across / 60 &&
                    queue.count >= span * thickness / 5
                // Stamp ink can border a perfectly blank margin like a stain.
                guard redInk * 5 < queue.count,
                      near < base, far + gap < limit, sideStripe || cornerOrFinger else { continue }
                // Follow the shape of the obstruction. A page number may
                // sit beside a thin section of the stripe, above a wider thumb.
                var ends = [Int](repeating: -1, count: span)
                for entry in queue {
                    let row = entry / limit - start
                    ends[row] = max(ends[row], entry % limit)
                }
                let separated = ends.enumerated().allSatisfy { offset, depth in
                    guard depth >= 0 else { return true }
                    return (depth + 1...depth + gap).allSatisfy { probe in
                        let i = index(start + offset, probe)
                        return fill[i] || (f.valid[i] && f.paperish[i] && f.lum[i] >= 0.89 * f.localPaper[i])
                    }
                }
                guard separated else { continue }
                for entry in queue { fill[index(entry / limit, entry % limit)] = true }
            }
        }
    }

    private struct Pixel {
        let red: Int
        let green: Int
        let blue: Int
        var alpha = 255

        var maximum: Int { max(red, green, blue) }
        var minimum: Int { min(red, green, blue) }
        var isOpaque: Bool { alpha >= 250 }

        var isSkin: Bool {
            let cb = 128 + (-43 * red - 85 * green + 128 * blue) / 256
            let cr = 128 + (128 * red - 107 * green - 21 * blue) / 256
            return isOpaque && red >= 105 && red - green >= 12 && green > blue
                && (77...127).contains(cb) && (133...173).contains(cr)
        }

        var isInk: Bool { isOpaque && maximum < 108 && maximum - minimum <= 36 }

        /// 肤色、并且不是这张纸本身的颜色。米黄纸、旧书暖黄纸（如 240,225,212）落在常用肤色范围里，
        /// 不排除的话会从页边一路漫进正文、把没有手指的页判成需要重拍。
        /// 纸色判断看两样：和纸色的 RGB 距离 ≤ 20（均匀的纸），或色度（各通道 ÷ 亮度）和纸差 ≤ 0.07（纸面阴影、渐暗）
        func isSkin(on paper: Pixel) -> Bool {
            isSkin && distance(to: paper) > 20 && chromaDistance(to: paper) > 0.07
        }

        func chromaDistance(to other: Pixel) -> Double {
            let l0 = max(8, 0.299 * Double(red) + 0.587 * Double(green) + 0.114 * Double(blue))
            let l1 = max(8, 0.299 * Double(other.red) + 0.587 * Double(other.green) + 0.114 * Double(other.blue))
            return max(abs(Double(red) / l0 - Double(other.red) / l1),
                       abs(Double(green) / l0 - Double(other.green) / l1),
                       abs(Double(blue) / l0 - Double(other.blue) / l1))
        }

        func distance(to other: Pixel) -> Int {
            max(abs(red - other.red), abs(green - other.green), abs(blue - other.blue))
        }
    }

    private enum Edge: CaseIterable {
        case left, right, top, bottom

        func length(in bitmap: Bitmap) -> Int {
            self == .left || self == .right ? bitmap.height : bitmap.width
        }

        func perpendicularLength(in bitmap: Bitmap) -> Int {
            self == .left || self == .right ? bitmap.width : bitmap.height
        }

        func point(in bitmap: Bitmap, inset: Int, offset: Int) -> (x: Int, y: Int) {
            switch self {
            case .left: (inset, offset)
            case .right: (bitmap.width - 1 - inset, offset)
            case .top: (offset, inset)
            case .bottom: (offset, bitmap.height - 1 - inset)
            }
        }
    }

    private struct Bitmap {
        let bytes: UnsafeMutablePointer<UInt8>
        let stride: Int
        let width: Int
        let height: Int

        func pixel(x: Int, y: Int) -> Pixel {
            let index = y * stride + x * 4
            return Pixel(
                red: Int(bytes[index]), green: Int(bytes[index + 1]),
                blue: Int(bytes[index + 2]), alpha: Int(bytes[index + 3])
            )
        }

        func setPaper(_ paper: Pixel, x: Int, y: Int) {
            let index = y * stride + x * 4
            bytes[index] = UInt8(paper.red)
            bytes[index + 1] = UInt8(paper.green)
            bytes[index + 2] = UInt8(paper.blue)
            bytes[index + 3] = 255
        }

        func paperColor() -> Pixel? {
            let step = max(1, min(width, height) / 48)
            var red = 0, green = 0, blue = 0, paperCount = 0, sampleCount = 0
            for y in Swift.stride(from: height / 8, to: height - height / 8, by: step) {
                for x in Swift.stride(from: width / 8, to: width - width / 8, by: step) {
                    sampleCount += 1
                    let value = pixel(x: x, y: y)
                    guard value.isOpaque, value.minimum >= 168, value.maximum - value.minimum <= 32 else { continue }
                    red += value.red
                    green += value.green
                    blue += value.blue
                    paperCount += 1
                }
            }
            guard paperCount > 0, paperCount * 100 >= sampleCount * 15 else { return nil }
            return Pixel(red: red / paperCount, green: green / paperCount, blue: blue / paperCount)
        }

        func stripDepth(at edge: Edge, paper: Pixel) -> Int {
            let maximumDepth = edge.perpendicularLength(in: self) / 20
            let length = edge.length(in: self)
            let outer = edge.point(in: self, inset: 0, offset: length / 2)
            let surface = pixel(x: outer.x, y: outer.y)
            guard surface.isOpaque, !surface.isSkin, surface.distance(to: paper) >= 35 else { return 0 }

            // A solid strip must meet paper within 5%. A mixed line may contain text.
            for depth in 0...maximumDepth {
                var similarToSurface = 0
                var similarToPaper = 0
                var hasOtherColor = false
                var opaqueCount = 0
                for offset in 0..<length {
                    let point = edge.point(in: self, inset: depth, offset: offset)
                    let color = pixel(x: point.x, y: point.y)
                    guard color.isOpaque else { continue }
                    opaqueCount += 1
                    if color.distance(to: surface) <= 18 {
                        similarToSurface += 1
                    } else if color.distance(to: paper) <= 28 {
                        similarToPaper += 1
                    } else {
                        hasOtherColor = true
                    }
                }
                guard opaqueCount * 10 >= length * 9 else { return 0 }
                if similarToSurface * 10 >= opaqueCount * 9 {
                    // Preserve colored notes as well as dark printing on the margin.
                    if hasOtherColor { return 0 }
                    continue
                }
                return depth >= 2 && similarToPaper * 10 >= opaqueCount * 9 ? depth : 0
            }
            return 0
        }

        func skinSeed(at edge: Edge, after depth: Int, offset: Int, paper: Pixel) -> (x: Int, y: Int)? {
            // Perspective correction and downsampling can add a fractional edge pixel.
            for inset in depth...(depth + 2) {
                let point = edge.point(in: self, inset: inset, offset: offset)
                let value = pixel(x: point.x, y: point.y)
                if value.isOpaque {
                    return value.isSkin(on: paper) && isInEdgeBand(x: point.x, y: point.y) ? point : nil
                }
            }
            return nil
        }

        private func isInEdgeBand(x: Int, y: Int) -> Bool {
            let bandX = width * 8 / 100
            let bandY = height * 8 / 100
            return x < bandX || x >= width - bandX || y < bandY || y >= height - bandY
        }

        func cleanConnectedSkin(
            from start: (x: Int, y: Int), paper: Pixel, visited: inout [Bool]
        ) -> (changed: Bool, needsRetake: Bool) {
            let first = start.y * width + start.x
            guard !visited[first] else { return (false, false) }
            var component = [first]
            visited[first] = true
            var head = 0
            var obstruction = false

            func visit(_ x: Int, _ y: Int) {
                guard x >= 0, y >= 0, x < width, y < height else { return }
                let index = y * width + x
                guard !visited[index] else { return }
                let value = pixel(x: x, y: y)
                if value.isInk { obstruction = true }
                guard value.isSkin(on: paper) else { return }
                guard isInEdgeBand(x: x, y: y) else {
                    obstruction = true
                    return
                }
                visited[index] = true
                component.append(index)
            }

            while head < component.count {
                let index = component[head]
                head += 1
                let x = index % width
                let y = index / width
                visit(x - 1, y)
                visit(x + 1, y)
                visit(x, y - 1)
                visit(x, y + 1)
            }

            guard !obstruction else { return (false, true) }
            guard component.count >= 8 else { return (false, false) }
            for index in component { setPaper(paper, x: index % width, y: index / width) }
            return (true, false)
        }
    }
}
