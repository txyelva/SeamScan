import CoreGraphics
import Vision

/// A local correction supported by the ink on one row. Outside that support
/// the correction stays constant, so short rows cannot impose an edge slope.
struct BookBaselineAdjustment: Codable, Equatable, Sendable {
    var left = 0.0
    var right = 0.0
    var atLeft = 0.0
    var atRight = 0.0
    var samples: [Double]? = nil

    var isValid: Bool {
        [left, right, atLeft, atRight].allSatisfy(\.isFinite) && left <= right
            && (samples?.allSatisfy(\.isFinite) ?? true)
    }

    func offset(at x: Double) -> Double {
        guard left < right else { return atLeft }
        let t = (min(right, max(left, x)) - left) / (right - left)
        if let samples, samples.count > 1 {
            let position = t * Double(samples.count - 1)
            let i = min(samples.count - 2, Int(position))
            return samples[i] + (position - Double(i)) * (samples[i + 1] - samples[i])
        }
        return atLeft + t * (atRight - atLeft)
    }

    var minimum: Double { samples?.min() ?? min(atLeft, atRight) }
    var maximum: Double { samples?.max() ?? max(atLeft, atRight) }
}

extension Dewarp {
    func refinedBookModel(_ original: Analysis?, image: CGImage, plane: Plane, ink: [Bool]) -> Analysis? {
        guard refinesBookBaselines, (original?.lineCount ?? 8) >= 8,
              let raster = PageRaster(image, maxLongSide: 2200)?.makeImage() else { return original }
        let scale = Double(image.width) / Double(plane.width)
        let width = Double(image.width), height = Double(image.height)
        let fragments = Self.glyphFragments(raster, width: width, height: height)
        guard !fragments.isEmpty else { return original }
        let pageColumns = Self.textPageColumns(fragments, width: width, height: height)
        let tracks = Self.glyphTracks(fragments, body: original, width: width,
                                     pageColumns: pageColumns, plane: plane, ink: ink, scale: scale)
        var body: Analysis
        if let original {
            body = original
        } else {
            // Near-flat text can still have a visible global residual lean.
            // Require one full column, generous margins, and a small transform.
            let wide = tracks.filter { ($0.last!.x - $0[0].x) >= width * 0.40 }
            guard wide.count >= 8,
                  let first = wide.first, let last = wide.last,
                  first.map(\.y).min()! > height * 0.08, last.map(\.y).max()! < height * 0.92 else { return nil }
            let levels = wide.map { Self.median($0.map { Double($0.y) }) }.sorted()
            let gaps = zip(levels, levels.dropFirst()).map { $1 - $0 }
            let pitch = Self.median(gaps)
            let left = Self.median(wide.map { Double($0[0].x) })
            let right = Self.median(wide.map { Double($0.last!.x) })
            guard right - left >= width * 0.42, pitch >= height * 0.014,
                  pitch <= height * maximumPitchFraction,
                  gaps.allSatisfy({ $0 >= pitch * 0.54 && $0 <= pitch * 2.7 }),
                  wide.allSatisfy({ points in
                      let l = points[0].y, r = points.last!.y
                      return abs(r - l) <= pitch * 0.34
                  }) else { return nil }
            body = Analysis(rows: levels, levels: levels, p: Array(repeating: 0, count: 7),
                            q: Array(repeating: 0, count: 7), x0: left, x1: right,
                            yCenter: levels[levels.count / 2], yScale: height,
                            targets: levels, maxShift: 0, pitch: pitch)
        }
        body.textPageColumns = pageColumns
        var model = body
        model.baselineAdjustments = Array(repeating: BookBaselineAdjustment(), count: model.lineCount)
        var accepted: [Double] = []
        // A longer track has stronger evidence than a fragment of the same row.
        for points in tracks.sorted(by: { $0.count > $1.count }) {
            let levels = points.map { body.projectedLevel(of: $0) }.sorted()
            let target = levels[levels.count / 2]
            guard !accepted.contains(where: { abs($0 - target) < body.pitch * 0.48 }) else { continue }
            let nearest = body.targets.indices.min { abs(body.targets[$0] - target) < abs(body.targets[$1] - target) }!
            let distance = abs(body.targets[nearest] - target)
            let matchesRow = distance < body.pitch * 0.27
            // Keep paragraph short lines in the middle of the established body.
            // A separated top/bottom band also requires its own reliable track.
            let separated = distance > body.pitch * 0.57
            let outside = target < body.targets[0] || target > body.targets[body.lineCount - 1]
            let short = Double(points.last!.x - points[0].x) < (body.x1 - body.x0) * 0.60
            let continuesBody = outside && short && points.count >= 4
                && (0.68...1.28).contains(distance / body.pitch)
            guard matchesRow || continuesBody || (separated && (!outside || (short && distance > body.pitch * 1.4)))
            else { continue }
            let y = matchesRow ? body.targets[nearest] : target
            guard y > max(0.5, body.pitch * 0.62), y < height - body.pitch * 0.62 else { continue }
            let residuals = points.map { (x: Double($0.x), y: Double($0.y) - body.modelY(at: y, column: $0.x)) }
            let minimumGlyphs = points.count < 4 && matchesRow ? 2 : 4
            guard let adjustment = fitBookAdjustment(residuals, pitch: body.pitch, scale: scale,
                                                     outside: outside, minimumGlyphs: minimumGlyphs) else { continue }

            var updated = model
            if let index = updated.targets.firstIndex(of: y) {
                updated.baselineAdjustments?[index] = adjustment
            } else {
                let index = updated.targets.firstIndex(where: { $0 > y }) ?? updated.lineCount
                let pair = body.controls(at: y)
                updated.targets.insert(y, at: index)
                updated.rows.insert(pair.row, at: index)
                updated.levels.insert(pair.level, at: index)
                updated.baselineAdjustments?.insert(adjustment, at: index)
            }
            guard preservesBookSpacing(updated, width: width) else { continue }
            model = updated
            accepted.append(target)
        }
        guard !accepted.isEmpty,
              !squeezesEdgeContent(model, ink: ink, plane: plane, scale: scale, height: height) else {
            return original == nil ? nil : body
        }
        let maximum = model.targets.indices.reduce(0.0) { value, index in
            (0...16).reduce(value) { max($0, abs(model.lineY(index, at: width * Double($1) / 16) - model.targets[index])) }
        }
        let maximumAllowed = original == nil ? body.pitch * 0.34 : height * maximumShiftFraction
        guard maximum <= maximumAllowed else { return original == nil ? nil : body }
        model.maxShift = maximum
        return model
    }

    /// Detect the narrow band of repeat text from an adjacent page. A single mark
    /// or a folio cannot classify an edge as a second page.
    private static func textPageColumns(_ fragments: [[CGRect]], width: Double,
                                        height: Double) -> ClosedRange<Double>? {
        let rectangles = fragments.map { $0.reduce(CGRect.null) { $0.union($1) } }
        let longRows = rectangles.filter { $0.width >= width * 0.32 }
        guard longRows.count >= 8 else { return nil }
        let lefts = longRows.map { Double($0.minX) }.sorted()
        let rights = longRows.map { Double($0.maxX) }.sorted()
        let left = lefts[lefts.count / 4], right = rights[rights.count * 3 / 4]
        guard right - left >= width * 0.43 else { return nil }
        func edge(onRight: Bool) -> Double? {
            // Measure both sides in the same coordinate system, from the body toward the image edge.
            let bodyEdge = onRight ? right : width - left
            guard bodyEdge >= width * 0.68, bodyEdge <= width * 0.86 else { return nil }
            let strips = rectangles.filter { rect in
                let inner = onRight ? rect.minX : width - rect.maxX
                return inner >= bodyEdge + width * 0.045 && rect.width <= width * 0.15
            }
            let bands = Set(strips.map { Int($0.midY / (height * 0.075)) })
            guard bands.count >= 6, let nearest = strips.map({ onRight ? $0.minX : width - $0.maxX }).min() else { return nil }
            let cutoff = min(nearest - width * 0.01, bodyEdge + width * 0.065)
            return cutoff >= width * 0.72 ? cutoff : nil
        }
        switch (edge(onRight: false), edge(onRight: true)) {
        case (nil, let right?): return 0...right
        case (let left?, nil): return (width - left)...width
        default: return nil
        }
    }

    private static func glyphFragments(_ image: CGImage, width: Double, height: Double) -> [[CGRect]] {
        let request = VNDetectTextRectanglesRequest()
        request.reportCharacterBoxes = true
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { fragment in
            let boxes = (fragment.characterBoxes ?? []).map { part in
                let bounds = part.boundingBox
                return CGRect(x: bounds.minX * width, y: (1 - bounds.maxY) * height,
                              width: bounds.width * width, height: bounds.height * height)
            }
            return boxes.count >= 2 ? boxes : nil
        }
    }

    private static func glyphTracks(_ fragments: [[CGRect]], body: Analysis?, width: Double,
                                    pageColumns: ClosedRange<Double>?, plane: Plane, ink: [Bool],
                                    scale: Double) -> [[CGPoint]] {
        let typicalHeight = median(fragments.flatMap { $0.map { Double($0.height) } })
        guard typicalHeight >= 3 else { return [] }
        let margin = width * 0.04
        let left = (body?.x0 ?? width * 0.08) - margin
        let right = (body?.x1 ?? width * 0.92) + margin
        let slopes = fragments.compactMap { fragment -> Double? in
            let sorted = fragment.sorted { $0.midX < $1.midX }
            guard let a = sorted.first, let b = sorted.last, b.midX - a.midX > width * 0.19 else { return nil }
            return (b.midY - a.midY) / (b.midX - a.midX)
        }
        let slope = median(slopes)
        let nominalPitch = body?.pitch ?? typicalHeight * 1.85
        let marks = fragments.flatMap { fragment in
            fragment.compactMap { glyph -> (box: CGRect, level: Double)? in
                guard glyph.midX >= left, glyph.midX <= right,
                      pageColumns?.contains(glyph.midX) ?? true else { return nil }
                let center = CGPoint(x: glyph.midX, y: glyph.midY)
                let level = body?.projectedLevel(of: center) ?? (center.y - slope * (center.x - width * 0.5))
                let isolated = body.map { level < $0.targets[0] - nominalPitch || level > $0.targets[$0.lineCount - 1] + nominalPitch } ?? false
                guard glyph.height >= typicalHeight * (isolated ? 0.38 : 0.65),
                      glyph.height <= typicalHeight * 1.55 else { return nil }
                return (glyph, level)
            }
        }.sorted { $0.level < $1.level }
        var groups: [[CGRect]] = []
        var center = -Double.infinity
        for mark in marks {
            if groups.isEmpty || mark.level - center > nominalPitch * 0.28 {
                groups.append([mark.box])
                center = mark.level
            } else {
                let index = groups.count - 1
                groups[index].append(mark.box)
                center += (mark.level - center) / Double(groups[index].count)
            }
        }
        return groups.compactMap { group in
            guard group.count >= 2 else { return nil }
            let head = group[0]
            let level = body?.projectedLevel(of: CGPoint(x: head.midX, y: head.midY))
            let isolated = body.flatMap { model in level.map {
                $0 < model.targets[0] - nominalPitch || $0 > model.targets[model.lineCount - 1] + nominalPitch
            }} ?? false
            let h = median(group.map { Double($0.height) })
            let glyphs = group.filter { $0.height >= h * 0.79 }.sorted { $0.midX < $1.midX }
            guard let first = glyphs.first, let last = glyphs.last else { return nil }
            let followsBodyMargin = !isolated && (body.map { model in
                first.midX >= model.x0 - width * 0.06 && first.midX <= model.x0 + width * 0.09
            } ?? false)
            let minimumGlyphs = followsBodyMargin ? 2 : 4
            let minimumSpan = followsBodyMargin ? 0.022 : 0.08
            guard glyphs.count >= minimumGlyphs, last.midX - first.midX >= width * minimumSpan else { return nil }
            return glyphs.map {
                let bottom = inkBottom(of: $0, plane: plane, ink: ink, scale: scale)
                return CGPoint(x: $0.midX, y: bottom - h * 0.5)
            }
        }
    }

    private static func inkBottom(of glyph: CGRect, plane: Plane, ink: [Bool], scale: Double) -> Double {
        let left = max(0, Int((glyph.minX + glyph.width * 0.10) / scale))
        let right = min(plane.width, Int((glyph.maxX - glyph.width * 0.10) / scale) + 1)
        let bottom = min(plane.height - 1, Int((glyph.maxY + glyph.height * 0.07) / scale))
        let top = max(0, Int((glyph.maxY - glyph.height * 0.32) / scale))
        guard right > left, bottom >= top else { return glyph.maxY }
        for y in stride(from: bottom, through: top, by: -1) {
            let hits = (left..<right).reduce(0) { $0 + (ink[y * plane.width + $1] ? 1 : 0) }
            if hits >= max(2, (right - left) / 7) { return Double(y + 1) * scale }
        }
        return glyph.maxY
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private func fitBookAdjustment(_ points: [(x: Double, y: Double)], pitch: Double,
                                   scale: Double, outside: Bool, minimumGlyphs required: Int) -> BookBaselineAdjustment? {
        guard points.count >= required, let left = points.first?.x, let right = points.last?.x, right > left else { return nil }
        let order = points.count >= 25 ? 5 : (points.count >= 14 ? 4 : 2)
        let normalized = points.map { (x: 2 * ($0.x - left) / (right - left) - 1, y: $0.y) }
        func fit(_ data: [(x: Double, y: Double)]) -> [Double]? {
            var a = [Double](repeating: 0, count: order * order)
            var b = [Double](repeating: 0, count: order)
            for (x, y) in data {
                var powers = [1.0]
                for _ in 1..<(2 * order - 1) { powers.append(powers.last! * x) }
                for i in 0..<order {
                    b[i] += powers[i] * y
                    for j in 0..<order { a[i * order + j] += powers[i + j] }
                }
            }
            return Self.solve(a, b, size: order)
        }
        func value(_ coefficients: [Double], at x: Double) -> Double {
            coefficients.reversed().reduce(0) { $0 * x + $1 }
        }
        guard let initial = fit(normalized) else { return nil }
        let errors = normalized.map { abs($0.y - value(initial, at: $0.x)) }
        let cutoff = max(scale * 1.4, Self.median(errors) * 2.7)
        let inliers = zip(normalized, errors).compactMap { $0.1 <= cutoff ? $0.0 : nil }
        guard inliers.count >= max(required - 1, points.count * 3 / 4), let refined = fit(inliers) else { return nil }
        let scatter = Self.median(inliers.map { abs($0.y - value(refined, at: $0.x)) })
        let sampled = (0...16).map { value(refined, at: Double($0) / 8 - 1) }
        let minimum = sampled.min()!, maximum = sampled.max()!
        let limit = pitch * (outside ? 0.35 : 0.30)
        guard scatter <= max(scale * 1.15, pitch * 0.045),
              max(abs(minimum), abs(maximum)) <= limit,
              maximum - minimum >= scale * 0.38 else { return nil }
        return BookBaselineAdjustment(left: left, right: right, atLeft: sampled[0],
                                       atRight: sampled[16], samples: sampled)
    }

    private func preservesBookSpacing(_ model: Analysis, width: Double) -> Bool {
        guard let corrections = model.baselineAdjustments else { return true }
        for index in model.targets.indices.dropFirst() {
            let a = corrections[index - 1], b = corrections[index]
            let gap = model.targets[index] - model.targets[index - 1]
            let baseline = model.rows[index] - model.rows[index - 1]
            let level = (model.levels[index] - model.levels[index - 1]) / model.yScale
            let worst = b.minimum - a.maximum
            guard model.q.allSatisfy({ baseline + $0 * level + worst >= gap * 0.30 }),
                  model.lineY(index, at: 0) - model.lineY(index - 1, at: 0) >= gap * 0.30,
                  model.lineY(index, at: width) - model.lineY(index - 1, at: width) >= gap * 0.30 else { return false }
        }
        return true
    }
}

private extension Dewarp.Analysis {
    func controls(at y: Double) -> (row: Double, level: Double) {
        let i = targets.firstIndex(where: { $0 > y }) ?? lineCount
        if i == 0 { return (rows[0] + y - targets[0], levels[0]) }
        if i == lineCount { return (rows[i - 1] + y - targets[i - 1], levels[i - 1]) }
        let t = (y - targets[i - 1]) / (targets[i] - targets[i - 1])
        return (rows[i - 1] + t * (rows[i] - rows[i - 1]), levels[i - 1] + t * (levels[i] - levels[i - 1]))
    }

    func modelY(at y: Double, column x: Double) -> Double {
        let i = targets.firstIndex(where: { $0 > y }) ?? lineCount
        if i == 0 { return lineY(0, at: x) + y - targets[0] }
        if i == lineCount { return lineY(i - 1, at: x) + y - targets[i - 1] }
        let t = (y - targets[i - 1]) / (targets[i] - targets[i - 1])
        let a = lineY(i - 1, at: x)
        return a + t * (lineY(i, at: x) - a)
    }

    func projectedLevel(of p: CGPoint) -> Double {
        let heights = targets.indices.map { lineY($0, at: p.x) }
        let i = heights.firstIndex(where: { $0 > p.y }) ?? lineCount
        if i == 0 { return targets[0] + p.y - heights[0] }
        if i == lineCount { return targets[i - 1] + p.y - heights[i - 1] }
        let t = (p.y - heights[i - 1]) / (heights[i] - heights[i - 1])
        return targets[i - 1] + t * (targets[i] - targets[i - 1])
    }
}
