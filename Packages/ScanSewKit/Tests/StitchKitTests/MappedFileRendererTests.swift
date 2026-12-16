import CoreGraphics
import Darwin
import Foundation
import SharedKit
import Testing
@testable import StitchKit

@Suite("超长图渲染（M1-4）")
struct MappedFileRendererTests {
    @Test("写出的 PNG 与内存渲染逐像素一致")
    func matchesInMemoryRenderer() throws {
        let fixture = SyntheticScreenshots.make()
        let plan = try StitchPlanner.makePlan(fixture.analysis)
        let url = FileManager.default.temporaryDirectory.appending(path: "scansew-mapped-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try MappedFileStitchRenderer().render(plan, source: InMemoryImageSource(fixture.screenshots), to: url, format: .png)
        let written = try ImageFile.load(url)
        #expect(PixelCompare.firstDifference(written, fixture.expected) == nil)
    }

    @Test("截图外框不遮挡内容，映射文件与单张截屏使用相同布局", arguments: ScreenshotFrame.allCases)
    func framedPNG(_ style: ScreenshotFrame) throws {
        let fixture = SyntheticScreenshots.make()
        let plan = try StitchPlanner.makePlan(fixture.analysis)
        let layout = style.layout(for: plan.canvasSize)
        let url = FileManager.default.temporaryDirectory.appending(path: "frame-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try MappedFileStitchRenderer().render(plan, source: InMemoryImageSource(fixture.screenshots),
                                               to: url, format: .png, frame: style)
        let output = try ImageFile.load(url)
        #expect(CGSize(width: output.width, height: output.height) == layout.size)
        #expect((layout.size == plan.canvasSize) == (style == .plain))
        let inner = CGRect(origin: CGPoint(x: layout.side, y: layout.top), size: plan.canvasSize)
        let content = try #require(output.cropping(to: inner))
        #expect(PixelCompare.firstDifference(content, fixture.expected) == nil)
        let direct = try style.applying(to: fixture.expected)
        #expect(PixelCompare.firstDifference(output, direct) == nil)
    }

    @Test("JPEG 高度限制包含外框")
    func framedJPEGLimit() {
        let size = CGSize(width: 100, height: 65_530)
        let plan = StitchPlan(canvasSize: size, fixedRegions: .none, segments: [], seams: [])
        let url = FileManager.default.temporaryDirectory.appending(path: "frame-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: StitchError.outputTooLarge(pixels: 110 * 65_544)) {
            try MappedFileStitchRenderer().render(plan, source: InMemoryImageSource([]),
                                                   to: url, format: .jpeg, frame: .phone)
        }
    }

    @Test("JPEG 超过 65535 像素高时提前报错")
    func jpegLimit() throws {
        let plan = StitchPlan(canvasSize: CGSize(width: 10, height: 70_000), fixedRegions: .none, segments: [], seams: [])
        let url = FileManager.default.temporaryDirectory.appending(path: "scansew-\(UUID().uuidString).jpg")
        #expect(throws: StitchError.outputTooLarge(pixels: 700_000)) {
            try MappedFileStitchRenderer().render(plan, source: InMemoryImageSource([]), to: url, format: .jpeg)
        }
    }

    /// 内存测试单独运行才准确（同进程的其他测试会占用内存），所以默认跳过：
    ///   SCANSEW_MEMORY_TEST=1 swift test --package-path Packages/ScanSewKit --filter MappedFileRendererTests
    /// scripts/test.sh 会单独跑这一步。
    @Test("100 张 1179×2556 截图导出 PNG：内存峰值增量 < 300 MB",
          .enabled(if: ProcessInfo.processInfo.environment["SCANSEW_MEMORY_TEST"] == "1"))
    func memoryPeak() throws {
        let fixed = FixedRegions(top: 290, bottom: 250)
        let source = LazyScreenshotSource(count: 100, width: 1179, height: 2556)
        let analysis = StitchAnalysis(
            imageSizes: Array(repeating: CGSize(width: 1179, height: 2556), count: 100),
            fixedRegions: fixed,
            overlaps: Array(repeating: OverlapResult(offset: 1500, confidence: 1), count: 99)
        )
        let plan = try StitchPlanner.makePlan(analysis)
        let url = FileManager.default.temporaryDirectory.appending(path: "scansew-memory-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }

        let monitor = FootprintMonitor()
        monitor.start()
        let started = ContinuousClock.now
        try MappedFileStitchRenderer().render(plan, source: source, to: url, format: .png)
        let elapsed = ContinuousClock.now - started
        let peakIncrease = monitor.stop()

        let megabytes = Double(peakIncrease) / 1_048_576
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int) ?? 0
        print("[memory] 画布 \(Int(plan.canvasSize.width))×\(Int(plan.canvasSize.height))，峰值增量 \(String(format: "%.0f", megabytes)) MB，耗时 \(elapsed)，PNG \(size / 1_048_576) MB")
        #expect(megabytes < 300)
        #expect(size > 0)

        // 对照组：同一任务用内存画布渲染，确认监测器能看到大块内存（证明上面的低峰值不是测量漏算）
        if ProcessInfo.processInfo.environment["SCANSEW_MEMORY_CONTROL"] == "1" {
            let control = FootprintMonitor()
            control.start()
            _ = try CoreGraphicsStitchRenderer().render(plan, source: source)
            let controlMB = Double(control.stop()) / 1_048_576
            print("[memory] 对照组（内存画布）峰值增量 \(String(format: "%.0f", controlMB)) MB")
            #expect(controlMB > 500)
        }
    }
}

/// 按需生成截图，不把 100 张同时放在内存里。
struct LazyScreenshotSource: StitchImageSource {
    let count: Int
    let width: Int
    let height: Int

    func pixelSize(at index: Int) throws -> CGSize { CGSize(width: width, height: height) }

    func image(at index: Int) throws -> CGImage {
        SyntheticScreenshots.drawImage(width: width, height: height) { ctx in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var rng = SplitMix64(seed: UInt64(index + 1))
            var y = 0
            while y < height {
                let h = Int(rng.next() % 40) + 20
                ctx.setFillColor(red: rng.unit(), green: rng.unit(), blue: rng.unit(), alpha: 1)
                ctx.fill(CGRect(x: 40, y: y, width: width - 80 - Int(rng.next() % 400), height: h - 8))
                y += h
            }
        }
    }

    func analysisImage(at index: Int, width: Int) throws -> CGImage { try image(at: index) }
}

/// 后台每 5 毫秒采样一次进程的 phys_footprint（与 iOS 判断内存超限用的是同一个指标）。
final class FootprintMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var peak: UInt64 = 0
    private var baseline: UInt64 = 0
    private var thread: Thread?

    static func current() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    func start() {
        baseline = Self.current()
        peak = baseline
        running = true
        let thread = Thread { [self] in
            while lock.withLock({ running }) {
                let value = Self.current()
                lock.withLock { peak = max(peak, value) }
                usleep(5_000)
            }
        }
        self.thread = thread
        thread.start()
    }

    /// 返回峰值相对开始时的增量（字节）。
    func stop() -> UInt64 {
        let final = Self.current()
        return lock.withLock {
            running = false
            peak = max(peak, final)
            return peak - baseline
        }
    }
}
