import Foundation
import LibraryKit
import Observation
import ScanKit
import SharedKit


/// 串行识别未处理的页面。逐页保存文字以便在下次打开 App 时接着识别。
@Observable
public final class ScanOCR {
    private let background: (any BackgroundActivity)?
    private let library: LibraryStore
    private let recognizer: any TextRecognizing
    private let retries: RecognitionRetryLedger
    private let includesEnglish: () -> Bool
    private var pending: [UUID] = []
    private var active: UUID?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var workerID: UUID?
    @ObservationIgnored private var foregroundActive = false

    public init(
        library: LibraryStore, recognizer: any TextRecognizing,
        background: (any BackgroundActivity)? = nil,
        retries: RecognitionRetryLedger = RecognitionRetryLedger(),
        includesEnglish: @escaping () -> Bool = {
            UserDefaults.standard.object(forKey: AppSettings.Key.ocrIncludeEnglish) as? Bool
                ?? AppSettings.Default.ocrIncludeEnglish
        }
    ) {
        self.background = background
        self.library = library
        self.recognizer = recognizer
        self.retries = retries
        self.includesEnglish = includesEnglish
    }

    public func isWorking(on id: UUID) -> Bool {
        active == id || pending.contains(id)
    }

    public func setForegroundActive(_ isActive: Bool) {
        foregroundActive = isActive
        if isActive { resumePending() }
    }

    private func resumePending() {
        do {
            // 连续失败到上限、或图片已经不在的页不再自动重试（见 RecognitionRetryLedger）
            for document in try library.search("")
            where document.pages.contains(where: { $0.recognizedText == nil && retries.shouldRetry($0.id) }) {
                enqueue(document.id)
            }
        } catch {
            Log.scan.error("无法读取待识别文档：\(error.localizedDescription)")
        }
    }

    /// 用户主动点「继续识别文字」：清掉这份文档的失败次数再识别。上限只挡回到前台时的自动重试。
    public func retry(_ id: UUID) {
        if let document = try? library.document(withID: id) {
            for page in document.pages where page.recognizedText == nil { retries.reset(page.id) }
        }
        enqueue(id)
    }

    public func enqueue(_ id: UUID) {
        guard !isWorking(on: id) else { return }
        pending.append(id)
        guard worker == nil else { return }

        let runID = UUID()
        workerID = runID
        let backgroundTask = background?.begin(name: "扫描文字识别") { [weak self] in
            Task { @MainActor in
                guard let self, self.workerID == runID else { return }
                self.worker?.cancel()
            }
        }
        worker = Task {
            defer {
                // 前台恢复可能发生在旧任务响应取消之前；清理后再从库里读一次待识别页。
                let shouldResume = Task.isCancelled && foregroundActive
                active = nil
                pending.removeAll()
                worker = nil
                workerID = nil
                backgroundTask?()
                if shouldResume { resumePending() }
            }
            while !pending.isEmpty, !Task.isCancelled {
                let id = pending.removeFirst()
                active = id
                do {
                    try await recognizeDocument(id)
                } catch is CancellationError {
                    break
                } catch {
                    Log.scan.error("无法完成文档识别：\(error.localizedDescription)")
                }
            }
        }
    }

    /// Ebook OCR uses Chinese and English. Keep the normal OCR path when English is disabled
    /// or the ebook pass yielded no text for a page.
    public func reuseEbookRecognition(_ results: [RecognizedText], for document: ScanDocument) {
        guard includesEnglish(), results.count == document.pages.count else { return }
        for (page, result) in zip(document.orderedPages, results) where !result.lines.isEmpty {
            do {
                try library.saveRecognition(text: result.plainText, layout: JSONEncoder().encode(result), for: page)
                library.removeRecognitionSource(documentID: document.id, pageID: page.id)
            } catch {
                Log.scan.error("无法复用电子书识别结果：\(error.localizedDescription)")
            }
        }
    }

    private func recognizeDocument(_ id: UUID) async throws {
        guard let document = try library.document(withID: id) else { return }
        let languages = includesEnglish() ? VisionTextRecognizer.defaultLanguages : ["zh-Hans"]
        let pages = document.orderedPages.filter { $0.recognizedText == nil && retries.shouldRetry($0.id) }.map {
            (id: $0.id, path: $0.processedImagePath ?? $0.originalImagePath)
        }
        for page in pages {
            try Task.checkCancellation()
            let url = library.url(forRelativePath: page.path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                retries.giveUp(page.id)
                Log.scan.error("扫描页图片不存在，不再识别：\(page.path)")
                continue
            }
            // 新页面识别同一份展平彩色图，旧侧文件仍按各自的坐标约定读取。
            let source = library.recognitionSource(documentID: id, pageID: page.id)
            let mapping = source.flatMap { PageRecognitionMapping.decode($0.mapping) }
            if source != nil, mapping == nil { Log.scan.error("页面坐标读不出，按显示图识别：\(page.path)") }
            do {
                let recognized = try await Self.recognize(at: mapping.flatMap { _ in source?.image } ?? url,
                                                          using: recognizer, languages: languages)
                let result = mapping?.apply(to: recognized) ?? recognized
                try Task.checkCancellation()
                guard let current = try library.document(withID: id) else { return }
                guard let storedPage = current.pages.first(where: { $0.id == page.id }) else { continue }
                let layout = try JSONEncoder().encode(result)
                try library.saveRecognition(text: result.plainText, layout: layout, for: storedPage)
                if source != nil { library.removeRecognitionSource(documentID: id, pageID: page.id) }
                retries.reset(page.id)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                retries.recordFailure(page.id)
                Log.scan.error("无法识别扫描页：\(error.localizedDescription)")
            }
        }
    }

    @concurrent
    private nonisolated static func recognize(
        at url: URL, using recognizer: any TextRecognizing, languages: [String]
    ) async throws -> RecognizedText {
        let image = try ImageFile.load(url)
        return try await recognizer.recognize(image, languages: languages)
    }
}

@MainActor
public protocol BackgroundActivity {
    func begin(name: String, expiration: @escaping @Sendable () -> Void) -> () -> Void
}
