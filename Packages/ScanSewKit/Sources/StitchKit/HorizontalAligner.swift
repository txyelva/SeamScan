import CoreGraphics
import Foundation

/// Geometry of one input in the common pixel space. A negative crop origin adds left padding.
public struct StitchInputGeometry: Equatable, Codable, Sendable {
    public let scaledSize: CGSize
    public let cropX: Int
    public let width: Int
    public let globalX: Int
    public let pairShiftY: Int?
}

extension StitchAnalysis {
    /// The editor and renderer share the exact pixel space used by detection.
    public func alignedSource(_ source: any StitchImageSource) -> any StitchImageSource {
        AlignedImageSource.wrap(source, geometry: inputGeometry)
    }
}

struct AlignedImageSource: StitchImageSource {
    let base: any StitchImageSource
    let geometry: [StitchInputGeometry]

    static func wrap(_ source: any StitchImageSource, geometry: [StitchInputGeometry]) -> any StitchImageSource {
        guard !geometry.isEmpty, (source as? Self)?.geometry != geometry else { return source }
        return Self(base: source, geometry: geometry)
    }

    var count: Int { base.count }

    func pixelSize(at index: Int) throws -> CGSize {
        guard geometry.indices.contains(index) else { throw StitchError.renderFailed }
        let entry = geometry[index]
        return CGSize(width: CGFloat(entry.width), height: entry.scaledSize.height)
    }

    func image(at index: Int) throws -> CGImage {
        try align(base.image(at: index), at: index)
    }

    func fullResolutionAnalysisImage(at index: Int) throws -> CGImage {
        try align(base.fullResolutionAnalysisImage(at: index), at: index)
    }

    private func align(_ original: CGImage, at index: Int) throws -> CGImage {
        guard geometry.indices.contains(index) else { throw StitchError.renderFailed }
        var image = original
        let entry = geometry[index]
        if entry.scaledSize != CGSize(width: image.width, height: image.height) {
            image = try ImageScaling.resize(image, to: entry.scaledSize)
        }
        if entry.cropX >= 0, entry.cropX <= image.width - entry.width {
            guard let cropped = image.cropping(to: CGRect(x: entry.cropX, y: 0, width: entry.width, height: image.height))
            else { throw StitchError.renderFailed }
            return cropped
        }
        guard let context = CGContext(data: nil, width: entry.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw StitchError.renderFailed
        }
        context.interpolationQuality = .none
        let left = max(0, -entry.cropX)
        let right = max(0, entry.width - left - image.width)
        if left > 0, let edge = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: image.height)) {
            context.draw(edge, in: CGRect(x: 0, y: 0, width: left, height: image.height))
        }
        if right > 0, let edge = image.cropping(to: CGRect(x: image.width - 1, y: 0, width: 1, height: image.height)) {
            context.draw(edge, in: CGRect(x: entry.width - right, y: 0, width: right, height: image.height))
        }
        context.draw(image, in: CGRect(x: -entry.cropX, y: 0, width: image.width, height: image.height))
        guard let result = context.makeImage() else { throw StitchError.renderFailed }
        return result
    }

    func analysisImage(at index: Int, width: Int) throws -> CGImage {
        let original = try fullResolutionAnalysisImage(at: index)
        guard width < original.width else { return original }
        let height = max(1, Int((Double(original.height) * Double(width) / Double(original.width)).rounded()))
        return try ImageScaling.resize(original, to: CGSize(width: width, height: height))
    }
}

enum HorizontalAligner {
    struct Peak {
        let x: Int
        let y: Int
        let cost: Double
    }

    static func geometry(_ source: any StitchImageSource, sizes: [CGSize], minimumOverlap: Int)
        throws -> (entries: [StitchInputGeometry], matched: Bool) {
        let minimum = Int(sizes.map(\.width).min() ?? 0)
        let maximum = Int(sizes.map(\.width).max() ?? 0)
        let normalizations: [[CGSize]] = maximum - minimum > minimum * 3 / 10
            ? [sizes, sizes.map { size in
                let width = Int(size.width)
                let factor = Int((Double(width) / Double(max(1, minimum))).rounded())
                guard factor > 1, factor <= 3,
                      abs(Double(width) / Double(factor) - Double(minimum)) <= Double(minimum) * 0.2 else { return size }
                return CGSize(width: width / factor, height: max(1, Int(size.height) / factor))
            }] : [sizes]
        for scaled in normalizations {
            var upper = try plane(source, index: 0, size: scaled[0])
            var origins = [0]
            var shifts: [Int?] = [nil]
            for index in scaled.indices.dropFirst() {
                try Task.checkCancellation()
                let lower = try plane(source, index: index, size: scaled[index])
                guard let peak = try match(upper, lower, minimumOverlap: minimumOverlap) else { break }
                origins.append(origins[index - 1] + peak.x)
                shifts.append(peak.y)
                upper = lower
            }
            guard origins.count == sizes.count else { continue }
            let left = origins.max() ?? 0
            let right = zip(origins, scaled).map { $0 + Int($1.width) }.min() ?? 0
            let width = right - left
            guard width >= 200, width >= Int(Double(minimum) * 0.75) else { continue }
            return (scaled.indices.map {
                StitchInputGeometry(scaledSize: scaled[$0], cropX: left - origins[$0], width: width,
                                    globalX: origins[$0], pairShiftY: shifts[$0])
            }, true)
        }
        return (sizes.map {
            let inset = (maximum - Int($0.width)) / 2
            return StitchInputGeometry(scaledSize: $0, cropX: -inset, width: maximum,
                                       globalX: inset, pairShiftY: nil)
        }, false)
    }

    static func plane(_ source: any StitchImageSource, index: Int, size: CGSize) throws -> LumaPlane {
        let image = try source.fullResolutionAnalysisImage(at: index)
        if image.width == Int(size.width), image.height == Int(size.height) { return try LumaPlane(image) }
        return try LumaPlane(ImageScaling.resize(image, to: size))
    }

    static func match(_ upper: LumaPlane, _ lower: LumaPlane, minimumOverlap: Int) throws -> Peak? {
        // Use the same sampling pitch in both images, retaining the original aspect ratio.
        let step = max(3, min(upper.width, lower.width) / 240)
        let a = downsample(upper, step: step)
        let b = downsample(lower, step: step)
        let bound = min(a.width, b.width) / 3
        let maxY = a.height - max(12, minimumOverlap / step)
        guard maxY >= 1, bound >= 1 else { return nil }
        var peaks: [Peak] = []
        for y in 0...maxY {
            if y.isMultiple(of: 32) { try Task.checkCancellation() }
            for x in -bound...bound {
                if let cost = score(a, b, x: x, y: y, sampling: .coarse), cost < 38 {
                    peaks.append(Peak(x: x, y: y, cost: cost))
                }
            }
        }
        peaks.sort { $0.cost < $1.cost }
        var refined: [Peak] = []
        var examined: [Peak] = []
        for candidate in peaks {
            guard examined.count < 12 else { break }
            guard !examined.contains(where: { abs($0.x - candidate.x) <= 2 && abs($0.y - candidate.y) <= 2 }) else { continue }
            examined.append(candidate)
            let x0 = candidate.x * step, y0 = candidate.y * step
            var best: Peak?
            for y in max(0, y0 - step)...(y0 + step) {
                for x in (x0 - step)...(x0 + step) {
                    if let cost = score(upper, lower, x: x, y: y, sampling: .refine), cost < (best?.cost ?? 18) {
                        best = Peak(x: x, y: y, cost: cost)
                    }
                }
            }
            if let best, let cost = score(upper, lower, x: best.x, y: best.y, sampling: .verify) {
                refined.append(Peak(x: best.x, y: best.y, cost: cost))
            }
        }
        refined.sort { $0.cost < $1.cost }
        guard let best = refined.first, best.cost < 8 else { return nil }
        guard !refined.dropFirst().contains(where: {
            (abs($0.x - best.x) > step || abs($0.y - best.y) > step) && $0.cost < best.cost + 2
        }) else { return nil }
        return best
    }

    /// Box-sample both images at the same pitch. Independently resizing to rounded widths
    /// changes the sampling pitch and creates an artificial horizontal drift.
    static func downsample(_ plane: LumaPlane, step: Int) -> LumaPlane {
        let width = plane.width / step, height = plane.height / step
        var pixels: [UInt8] = []
        pixels.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                var sum = 0
                for row in 0..<step {
                    let start = (y * step + row) * plane.width + x * step
                    for column in 0..<step { sum += Int(plane.pixels[start + column]) }
                }
                pixels.append(UInt8(sum / (step * step)))
            }
        }
        return LumaPlane(width: width, height: height, pixels: pixels)
    }

    enum Sampling {
        case coarse, refine, verify
    }

    /// Compare several interior bands, discounting the worst bands (fixed chrome or overlays).
    static func score(_ a: LumaPlane, _ b: LumaPlane, x: Int, y: Int, sampling: Sampling) -> Double? {
        let left = max(0, x), right = min(a.width, b.width + x)
        let width = right - left, height = min(a.height - y, b.height)
        guard width >= 16, height >= 12 else { return nil }
        let margin = width / 8
        let dx: Int
        let dy: Int
        switch sampling {
        case .coarse: (dx, dy) = (max(1, width / 15), max(1, height / 20))
        case .refine: (dx, dy) = (max(1, width / 70), 2)
        case .verify: (dx, dy) = (1, 1)
        }
        var bands: [Double] = []
        for band in 1...6 {
            let start = height * band / 8, end = height * (band + 1) / 8
            var difference = 0, count = 0, detail = 0
            for row in stride(from: start, to: end, by: dy) {
                let i = (row + y) * a.width
                let j = row * b.width - x
                for col in stride(from: left + margin, to: right - margin - 1, by: dx) {
                    let p = Int(a.pixels[i + col])
                    difference += abs(p - Int(b.pixels[j + col]))
                    detail += abs(p - Int(a.pixels[i + col + 1]))
                    count += 1
                }
            }
            if count > 0, detail * 2 >= count {
                bands.append(Double(difference) / Double(count))
            }
        }
        guard bands.count >= 4 else { return nil }
        return bands.sorted().prefix(4).reduce(0, +) / 4
    }
}
