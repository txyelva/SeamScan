import ScanSewAppCore
import LibraryKit
import ScanKit
import SharedKit
import Testing
import UIKit
@testable import ScanSew

@MainActor
struct ScanReviewTests {
    @Test("多页扫描按顺序使用默认滤镜保存，每页仍可手动切换")
    func savesDefaultFilterAcrossPages() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(inMemory: true, rootDirectory: root)
        let ocr = ScanOCR(library: library, recognizer: EmptyRecognizer())
        let widths = [320, 360, 400]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        var loaded: [Int] = []
        let model = ScanReviewModel(pageCount: widths.count, defaultFilter: AppSettings.Default.scanDefaultFilter) { index in
            loaded.append(index)
            let size = CGSize(width: widths[index], height: 420)
            return UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor(white: 0.95, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                UIColor(white: 0.50, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
            }
        }
        #expect(loaded.isEmpty)
        model.setFilter(.original, forPageAt: 1)
        let saved = await model.save(to: library, enhancer: CoreImageEnhancer(), ocr: ocr)
        try #require(saved)

        let document = try #require(try library.search("").first)
        let deadline = ContinuousClock.now + .seconds(5)
        while ocr.isWorking(on: document.id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(!ocr.isWorking(on: document.id))
        #expect(loaded == [0, 1, 2])
        #expect(document.orderedPages.map(\.filterRawValue) == ["enhanced", "original", "enhanced"])
        #expect(document.orderedPages.map { $0.processedImagePath != nil } == [true, false, true])
        let originalWidths = try document.orderedPages.map { page in
            let image = try ImageFile.load(library.url(forRelativePath: page.originalImagePath))
            return image.width
        }
        #expect(originalWidths == widths)
    }

    @Test("书籍模式自动拆分有书脊的跨页，低置信度保留整页")
    func detectsOnlyReliableBookSpreads() async throws {
        let pages = [makeBookImage(shadow: true), makeBookImage(shadow: false)]
        let model = ScanReviewModel(pageCount: pages.count, defaultFilter: .enhanced) { pages[$0] }

        await model.splitCurrentPageAutomatically()
        try #require(model.pages.count == 3)
        #expect(model.currentIndex == 0)
        model.setUnifiedBookLayout(false)
        let left = try await model.preview(for: model.pages[0], using: CoreImageEnhancer())
        let right = try await model.preview(for: model.pages[1], using: CoreImageEnhancer())
        let leftWidth = try #require(left.image.cgImage).width
        let rightWidth = try #require(right.image.cgImage).width
        #expect(leftWidth > rightWidth)
        #expect((780..<800).contains(leftWidth + rightWidth))
        #expect(model.canJoinCurrentSpread)

        model.currentIndex = 2
        await model.splitCurrentPageAutomatically()
        #expect(model.pages.count == 3)
        #expect(model.currentIndex == 2)
        #expect(model.errorMessage?.contains("手动拆分") == true)
    }

    @Test("预览默认逐页检测，保留普通单页、页序、当前选择和还原")
    func detectsBookSpreadsWhenOpeningReview() async throws {
        let spread = makeBookImage(shadow: true)
        let rotated = UIImage(cgImage: try #require(spread.cgImage), scale: 1, orientation: .right)
        let originals = [makeBookImage(shadow: true, width: 480), spread, makeBookImage(shadow: false), rotated]
        var visited: [Int] = []
        let model = ScanReviewModel(pageCount: originals.count, defaultFilter: .enhanced) { index in
            visited.append(index)
            return originals[index]
        }
        let originalIDs = model.pages.map(\.id)
        model.currentIndex = 2
        model.setFilter(.original, forPageAt: 0)
        #expect(visited.isEmpty)

        await model.detectBookSpreads()

        try #require(model.pages.count == 5)
        #expect(visited == [0, 1, 2, 3])
        #expect(model.currentIndex == 3)
        #expect([model.pages[0].id, model.pages[3].id, model.pages[4].id] == [originalIDs[0], originalIDs[2], originalIDs[3]])
        #expect(model.pages[0].processing.filter == .original)
        #expect(model.pages[1].processing.filter == .enhanced)
        #expect(model.pages[2].processing.filter == .enhanced)
        #expect(model.pages[1].crop?.start == 0)
        #expect(model.pages[2].crop?.end == 1)
        #expect(model.errorMessage == nil)

        model.currentIndex = 1
        model.joinCurrentSpread()
        let restoredID = model.pages[1].id
        await model.detectBookSpreads()
        #expect(model.pages.count == 4)
        #expect(model.pages[1].id == restoredID)
        #expect(visited == [0, 1, 2, 3])
    }

    /// 审查发现（2026-12-07）：拆页过程中用户翻了页，结束时 currentIndex 被改回开始时选中的页
    @Test("预览打开时拆页期间翻页：结束后停在正在看的那一页")
    func keepsPageViewedDuringDetection() async throws {
        let originals = [makeBookImage(shadow: true), makeBookImage(shadow: false), makeBookImage(shadow: false, width: 480)]
        var model: ScanReviewModel?
        var flipped = false
        model = ScanReviewModel(pageCount: originals.count, defaultFilter: .enhanced) { index in
            // 检测第一页（跨页）时，用户翻到了第 3 页
            if index == 0, !flipped { flipped = true; model?.currentIndex = 2 }
            return originals[index]
        }
        let review = try #require(model)
        let viewedID = review.pages[2].id
        #expect(review.currentIndex == 0)

        await review.detectBookSpreads()

        try #require(review.pages.count == 4)
        #expect(flipped)
        #expect(review.currentIndex == 3, "跳回了开始时的页：\(review.currentIndex)")
        #expect(review.pages[review.currentIndex].id == viewedID)
    }

    @Test("手动拆分保留全部像素、页序和逐页滤镜，两页可还原")
    func savesManuallySplitPagesInOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(inMemory: true, rootDirectory: root)
        let ocr = ScanOCR(library: library, recognizer: EmptyRecognizer())
        let model = ScanReviewModel(pageCount: 2, defaultFilter: .enhanced) { index in
            makeBookImage(shadow: false, width: index == 0 ? 800 : 480)
        }
        model.setFilter(.original, forPageAt: 0)
        model.splitCurrentPageManually(model.pages[0], at: 0.4)
        try #require(model.pages.count == 3)
        model.currentIndex = 1
        model.joinCurrentSpread()
        try #require(model.pages.count == 2)
        #expect(model.currentIndex == 0)
        let restored = try await model.preview(for: model.pages[0], using: CoreImageEnhancer())
        #expect(restored.image.cgImage?.width == 800)

        model.splitCurrentPageManually(model.pages[0], at: 0.4)
        model.setFilter(.grayscale, forPageAt: 1)
        let saved = await model.save(to: library, enhancer: CoreImageEnhancer(), ocr: ocr)
        try #require(saved)
        let document = try #require(try library.search("").first)
        #expect(document.orderedPages.map(\.filterRawValue) == ["original", "grayscale", "enhanced"])
        let widths = try document.orderedPages.map { page in
            try ImageFile.load(library.url(forRelativePath: page.originalImagePath)).width
        }
        #expect(widths == [320, 480, 480])
        let deadline = ContinuousClock.now + .seconds(5)
        while ocr.isWorking(on: document.id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!ocr.isWorking(on: document.id))
    }

    private func makeBookImage(shadow: Bool, width: CGFloat = 800) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: 520)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.97, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let gutter = width * 0.53
            if shadow {
                UIColor(white: 0.65, alpha: 1).setFill()
                context.fill(CGRect(x: gutter - 18, y: 0, width: 36, height: size.height))
                UIColor(white: 0.40, alpha: 1).setFill()
                context.fill(CGRect(x: gutter - 6, y: 0, width: 12, height: size.height))
            }
            UIColor(white: 0.08, alpha: 1).setFill()
            for row in 0..<32 {
                let y = CGFloat(40 + row * 14)
                context.fill(CGRect(x: 45, y: y, width: gutter - 96, height: 2))
                context.fill(CGRect(x: gutter + 46, y: y, width: width - gutter - 90, height: 2))
            }
        }
    }

    @Test("文字识别一直失败的页：连续 3 次后回到前台不再重试；手动「继续识别文字」清零重来")
    func ocrStopsRetryingAfterThreeFailures() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "ScanReviewTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = try LibraryStore(inMemory: true, rootDirectory: root)
        let recognizer = FailingRecognizer()
        let ocr = ScanOCR(library: library, recognizer: recognizer, retries: RecognitionRetryLedger(defaults: defaults))
        let document = try await library.createDocument(pageImages: [try makePlainImage()])

        for _ in 0..<5 {
            ocr.setForegroundActive(true)
            try await waitUntilIdle(ocr, document.id)
        }
        #expect(recognizer.calls == RecognitionRetryLedger.maximumFailures)
        #expect(!ocr.isWorking(on: document.id))

        ocr.retry(document.id)
        try await waitUntilIdle(ocr, document.id)
        #expect(recognizer.calls == RecognitionRetryLedger.maximumFailures + 1)
    }

    @Test("扫描页图片已经不在：不调用识别，回到前台也不再排队")
    func ocrGivesUpWhenImageIsMissing() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "ScanReviewTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = try LibraryStore(inMemory: true, rootDirectory: root)
        let recognizer = FailingRecognizer()
        let ocr = ScanOCR(library: library, recognizer: recognizer, retries: RecognitionRetryLedger(defaults: defaults))
        let document = try await library.createDocument(pageImages: [try makePlainImage()])
        for page in document.pages {
            try FileManager.default.removeItem(at: library.url(forRelativePath: page.processedImagePath ?? page.originalImagePath))
        }

        ocr.setForegroundActive(true)
        try await waitUntilIdle(ocr, document.id)
        ocr.setForegroundActive(true)
        #expect(!ocr.isWorking(on: document.id))
        #expect(recognizer.calls == 0)
    }

    private func waitUntilIdle(_ ocr: ScanOCR, _ id: UUID) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ocr.isWorking(on: id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!ocr.isWorking(on: id))
    }

    private func makePlainImage() throws -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 80), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 80))
        }
        return try #require(image.cgImage)
    }

    private nonisolated final class FailingRecognizer: TextRecognizing, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var calls: Int { lock.withLock { count } }
        func recognize(_ image: CGImage, languages: [String]) async throws -> RecognizedText {
            lock.withLock { count += 1 }
            throw ScanError.recognitionFailed
        }
    }

    private nonisolated struct EmptyRecognizer: TextRecognizing {
        func recognize(_ image: CGImage, languages: [String]) async throws -> RecognizedText {
            .empty
        }
    }
}
