import CaptureKit
import CoreGraphics
import Foundation
import SharedKit
import StitchKit
import Testing

@Suite(.serialized)
struct ScrollReplayTests {
    enum Scenario: String, CaseIterable {
        case list, stickyHeader, glassFooter, scrollbar

        var header: Int { self == .stickyHeader ? 56 : 0 }
        var glass: Int { self == .glassFooter ? 56 : 0 }
        var mask: NoiseMask { NoiseMask(rightColumns: 16) }
    }

    @Test(arguments: Scenario.allCases)
    func replay(_ scenario: Scenario) async throws {
        let width = 320, height = 560
        let starts = [0, 250, 500, 750, 836]
        let total = height + starts.last!
        let page = pageImage(width: width, height: total)
        let frames = starts.enumerated().map { index, row in
            draw(width, height) { context in
                let slice = page.cropping(to: CGRect(x: 0, y: row, width: width, height: height - scenario.header))!
                context.draw(slice, in: CGRect(x: 0, y: 0, width: width, height: slice.height))
                drawHeader(context, width, height, scenario.header)
                drawGlass(context, width, scenario.glass)
                if scenario == .scrollbar {
                    context.setFillColor(gray: 0.08, alpha: [0, 0.3, 0.8, 0.6, 0][index])
                    context.fill(CGRect(x: width - 16, y: height - 180 - index * 76, width: 16, height: 140))
                }
            }
        }
        let directory = try workspace()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = ScrollCaptureEngine(directory: directory, mask: scenario.mask)
        let clock = ContinuousClock()
        var times = [Double]()
        for (index, image) in frames.enumerated() {
            let start = clock.now
            _ = try await engine.ingest(ScrollFrame(image: image, timestamp: Double(index) * 0.1))
            times.append(milliseconds(start.duration(to: clock.now)))
        }
        let stop = clock.now
        let result = try await engine.finish()
        let finalTime = milliseconds(stop.duration(to: clock.now))
        let source = MaskedFileImageSource(result.keyframeURLs, mask: scenario.mask)
        let plan = try StitchPipeline().plan(result.analysis)
        let output = try CoreGraphicsStitchRenderer().render(plan, source: source)
        try #require(output.height == total, "Offsets: \(result.analysis.overlaps)")
        #expect(result.analysis.overlaps.map(\.offset) == [250, 250, 250, 86])
        #expect(plan.seams.allSatisfy { !$0.isLowConfidence })
        try #require(source.count == frames.count)
        for index in frames.indices {
            #expect(pixelErrors(try source.image(at: index), frames[index]) == 0)
        }

        let golden = draw(width, total) { context in
            let content = page.cropping(to: CGRect(x: 0, y: 0, width: width, height: total - scenario.header))!
            context.draw(content, in: CGRect(x: 0, y: 0, width: width, height: content.height))
            drawHeader(context, width, total, scenario.header)
            drawGlass(context, width, scenario.glass)
            if scenario == .scrollbar {
                // Preserve the actual alpha of the originating scrollbar at each correctly positioned seam.
                for segment in plan.segments {
                    let index = segment.sourceIndex
                    guard let edge = frames[index].cropping(to: CGRect(x: CGFloat(width - 16), y: segment.sourceRect.minY,
                                                                      width: 16, height: segment.sourceRect.height))
                    else { continue }
                    context.draw(edge, in: CGRect(x: width - 16, y: total - segment.destinationY - edge.height,
                                                  width: 16, height: edge.height))
                }
            }
        }
        let errors = pixelErrors(output, golden)
        #expect(errors == 0)
        let mean = times.reduce(0, +) / Double(times.count)
        print("[scroll-replay] \(scenario.rawValue) frames=\(source.count) pixels=\(width * total) errors=\(errors) ingestMeanMs=\(mean) ingestMaxMs=\(times.max() ?? 0) analysisMs=\(milliseconds(result.analysisDuration)) stopMs=\(finalTime)")
        if let path = ProcessInfo.processInfo.environment["SCANSEW_SCROLL_EVIDENCE"] {
            let evidence = URL(fileURLWithPath: path)
            for (index, image) in [frames[1], frames[2], output].enumerated() {
                try ImageFile.write(image, to: evidence.appending(path: "\(scenario.rawValue)-\(index).png"), format: .png)
            }
        }
    }

    @Test func dimensionsChangePreservesTail() async throws {
        let directory = try workspace()
        defer { try? FileManager.default.removeItem(at: directory) }
        let page = pageImage(width: 320, height: 620)
        let engine = ScrollCaptureEngine(directory: directory, mask: Scenario.list.mask)
        let first = try #require(page.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 560)))
        let tail = try #require(page.cropping(to: CGRect(x: 0, y: 60, width: 320, height: 560)))
        _ = try await engine.ingest(ScrollFrame(image: first, timestamp: 0))
        _ = try await engine.ingest(ScrollFrame(image: tail, timestamp: 0.03))
        let changed = try await engine.ingest(ScrollFrame(image: page, timestamp: 0.04))
        #expect(changed?.stopReason == .sizeChanged)
        let result = try await engine.finish()
        #expect(result.keyframeURLs.count == 2)
        #expect(result.analysis.overlaps.map(\.offset) == [60])
    }

    @Test func frameLimitPreservesCapturedImages() async throws {
        let directory = try workspace()
        defer { try? FileManager.default.removeItem(at: directory) }
        let page = pageImage(width: 320, height: 810)
        let engine = ScrollCaptureEngine(directory: directory, mask: Scenario.list.mask, frameLimit: 2)
        for row in [0, 250] {
            let frame = try #require(page.cropping(to: CGRect(x: 0, y: row, width: 320, height: 560)))
            let update = try await engine.ingest(ScrollFrame(image: frame, timestamp: Double(row) / 1000))
            if row > 0 { #expect(update?.stopReason == .frameLimit) }
        }
        #expect(try await engine.ingest(ScrollFrame(image: page, timestamp: 0.4)) == nil)
        let result = try await engine.finish()
        #expect(result.keyframeURLs.count == 2)
    }

    @Test func screenshotBatchUsesTenMinuteWindow() {
        let now = Date(timeIntervalSince1970: 10_000)
        let dates = [-30.0, -601, 1, -600, 0].map { now.addingTimeInterval($0) }
        #expect(RecentScreenshotBatch.indices(dates: dates, now: now) == [3, 0, 4])
        #expect(RecentScreenshotBatch.indices(dates: Array(dates.prefix(3)), now: now).isEmpty)
    }

    private func workspace() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ScrollReplay-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
    }

    private func draw(_ width: Int, _ height: Int, _ paint: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setShouldAntialias(false)
        context.interpolationQuality = .none
        paint(context)
        return context.makeImage()!
    }

    private func pageImage(width: Int, height: Int) -> CGImage {
        draw(width, height) { context in
            context.setFillColor(gray: 0.98, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var random: UInt64 = 14
            func next(_ bound: Int) -> Int {
                random = random &* 2862933555777941757 &+ 3037000493
                return Int((random >> 32) % UInt64(bound))
            }
            var y = 0
            while y < height {
                let rows = 17 + next(17)
                let bottom = height - y - rows
                context.setFillColor(red: 0.16, green: 0.41, blue: 0.83, alpha: 1)
                context.fill(CGRect(x: 14, y: bottom + 5, width: 12, height: 10 + next(5)))
                context.setFillColor(gray: CGFloat(next(35)) / 100, alpha: 1)
                context.fill(CGRect(x: 38, y: bottom + 12, width: 80 + next(150), height: 4 + next(4)))
                context.setFillColor(gray: 0.60, alpha: 1)
                context.fill(CGRect(x: 38, y: bottom + 4, width: 40 + next(200), height: 4))
                y += rows
            }
        }
    }

    private func drawHeader(_ context: CGContext, _ width: Int, _ height: Int, _ rows: Int) {
        guard rows > 0 else { return }
        context.setFillColor(red: 0.12, green: 0.22, blue: 0.43, alpha: 1)
        context.fill(CGRect(x: 0, y: height - rows, width: width, height: rows))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 35, y: height - 31, width: 68, height: 8))
    }

    private func drawGlass(_ context: CGContext, _ width: Int, _ rows: Int) {
        guard rows > 0 else { return }
        context.setFillColor(red: 0.85, green: 0.91, blue: 0.99, alpha: 0.73)
        context.fill(CGRect(x: 40, y: 0, width: width - 80, height: rows))
        for index in 1...3 {
            context.setFillColor(red: 0.13, green: 0.27, blue: 0.48, alpha: 1)
            context.fill(CGRect(x: index * width / 4 - 8, y: 18, width: 16, height: 21))
        }
    }

    private func pixelErrors(_ a: CGImage, _ b: CGImage) -> Int {
        guard a.width == b.width, a.height == b.height else { return -1 }
        let lhs = draw(a.width, a.height) { $0.draw(a, in: CGRect(x: 0, y: 0, width: a.width, height: a.height)) }
        let rhs = draw(b.width, b.height) { $0.draw(b, in: CGRect(x: 0, y: 0, width: b.width, height: b.height)) }
        let left = lhs.dataProvider!.data!, right = rhs.dataProvider!.data!
        let p = CFDataGetBytePtr(left)!, q = CFDataGetBytePtr(right)!
        var errors = 0
        for y in 0..<a.height {
            for x in 0..<a.width {
                let i = y * lhs.bytesPerRow + x * 4
                let j = y * rhs.bytesPerRow + x * 4
                if (0..<4).contains(where: { p[i + $0] != q[j + $0] }) { errors += 1 }
            }
        }
        return errors
    }
}
