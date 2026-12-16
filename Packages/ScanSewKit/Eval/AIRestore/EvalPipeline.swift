#if os(macOS) && DEBUG
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import LibraryKit
import os
import PDFKit
import ScanKit
import ScanSewAppCore

struct Check: Codable {
    let label: String
    let passed: Bool

    init(_ label: String, _ passed: Bool) {
        self.label = label
        self.passed = passed
    }
}

@MainActor
struct EvalEvidence {
    let pages: [AIRestoredPage?]
    let pdf: PDFDocument?
    let canvases: [CGSize]
    let scales: [Int: Double]
    let checks: [Check]
    let mockRequests: Int
}

/// All offline HTTP goes through this closure. Even a request the fixture cannot
/// identify throws locally; there is no fallback to a URLSession transport.
private struct MockTransport: Sendable {
    private struct State: Sendable {
        var attempts: [Int: Int] = [:]
        var unexpected = 0
    }

    let sample: GoldenCase
    let pages: [GoldenPage]
    let negativeControl: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())
    init(sample: GoldenCase, pages: [GoldenPage], negativeControl: Bool) {
        self.sample = sample
        self.pages = pages
        self.negativeControl = negativeControl
    }

    var attempts: [Int: Int] { state.withLock { $0.attempts } }
    var unexpected: Int { state.withLock { $0.unexpected } }

    func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard request.url?.host == "ai-restore-eval.invalid", request.httpMethod == "POST",
              let body = request.httpBody,
              let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let messages = json["messages"] as? [[String: Any]],
              let blocks = messages.last?["content"] as? [[String: Any]],
              blocks.contains(where: { ($0["type"] as? String) == "image_url" }),
              let prompt = blocks.compactMap({ $0["text"] as? String }).first,
              let index = pages.firstIndex(where: { $0.text.first.map { prompt.contains($0) } ?? false }),
              let url = request.url else {
            state.withLock { $0.unexpected += 1 }
            throw EvalError("Mock 收到了未匹配的模型请求")
        }
        let attempt = state.withLock { state in
            state.attempts[index, default: 0] += 1
            return state.attempts[index, default: 0]
        }
        if sample.kind == .timeout && attempt == 1 { throw URLError(.timedOut) }
        let limited = (sample.kind == .rateLimit && attempt == 1) ||
            (sample.kind == .partial && index == 1 && attempt <= 2)
        let html = negativeControl && sample.id == "chinese-book"
            ? "<article><p>⽂�</p></article>" : pages[index].reply
        let payload: [String: Any] = limited ? ["error": ["message": "fixture 429"]] : [
            "choices": [["message": ["content": html],
                         "finish_reason": sample.kind == .incomplete ? "length" : "stop"]]
        ]
        guard let response = HTTPURLResponse(url: url, statusCode: limited ? 429 : 200,
                                             httpVersion: "HTTP/1.1", headerFields: nil) else {
            throw EvalError("Mock HTTP 响应构造失败")
        }
        return (try JSONSerialization.data(withJSONObject: payload), response)
    }
}

@MainActor
enum EvalPipeline {
    static func offline(_ sample: GoldenCase, pages: [GoldenPage], root: URL,
                        negativeControl: Bool) async throws -> EvalEvidence {
        let transport = MockTransport(sample: sample, pages: pages, negativeControl: negativeControl)
        let client = VisionAPIClient(mockResponse: transport.respond)
        let model = VisionModel(id: "fixture-vision")
        let provider = VisionProvider(name: "Fixture", group: .custom,
                                      baseURL: "https://ai-restore-eval.invalid/v1", models: [model])
        let suite = "ScanSew.AIRestoreEval.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw EvalError("无法隔离评测设置") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let cacheRoot = root.appending(path: "cache")
        let cache = AIRestoreCache(root: cacheRoot)
        let store = AIProviderStore(defaults: defaults, client: client, cache: cache)
        store.installMacPreviewProvider(provider)
        let library = try LibraryStore(inMemory: true, rootDirectory: root.appending(path: "library"))
        let images = try pages.map { try scan($0) }
        let document = try await library.createDocument(title: sample.id, pageImages: images)
        for (index, scanPage) in document.orderedPages.enumerated() {
            let ocr = recognition(pages[index])
            try library.saveRecognition(text: ocr.plainText, layout: JSONEncoder().encode(ocr), for: scanPage)
        }
        let identity = EbookKey(document: document, library: library)
        let sources = ScanExport.pages(for: document, in: library)
        let controller = AIRestoration(exportsDirectory: root.appending(path: "exports"))
        defer { controller.reset() }
        var checks: [Check] = []
        var errors: [String] = []
        func start(_ indices: Set<Int>, using target: AIRestoration) async throws {
            target.start(.init(provider: provider, model: model, indices: indices), identity: identity,
                         sources: sources, store: store, style: .standard) { errors.append($0) }
            try await waitFor(target)
        }
        let all = Set(sources.indices)
        try await start(all, using: controller)

        switch sample.kind {
        case .blankScan:
            checks.append(Check("物理空页保留扫描件且无模型请求",
                                controller.pages.count == 1 && controller.pages[0]?.isArtwork == true && transport.attempts.isEmpty))
        case .emptyReply, .incomplete:
            let expected: VisionAPIError = sample.kind == .emptyReply ? .invalidResponse : .incompleteResponse
            checks += [
                Check("精确定位失败页及错误", controller.failures == [0: expected.localizedDescription]),
                Check("未生成虚假还原稿", !controller.hasPages && controller.artifact == nil),
                Check("非瞬态错误未重试", transport.attempts == [0: 1])
            ]
        case .timeout, .rateLimit:
            checks.append(Check("瞬态错误只自动重试一次并恢复", controller.failures.isEmpty && transport.attempts == [0: 2]))
        case .partial:
            let initial = controller.pages
            checks += [
                Check("自动退避后仍失败的索引与成功索引准确",
                      controller.failures == [1: VisionAPIError.rateLimit.localizedDescription] &&
                      initial.count == 3 && initial[0]?.html != nil && initial[1] == nil && initial[2]?.html != nil),
                Check("两侧成功页一次，429 仅自动重试一次", transport.attempts == [0: 1, 1: 2, 2: 1]),
                Check("部分恢复仍产出三页，失败页回退到本地版本",
                      pdf(controller)?.pageCount == 3 && controller.fitScales[1] == nil)
            ]
            try await start([1], using: controller)
            checks += [
                Check("单页手动重试回收且未重发相邻页",
                      controller.failures.isEmpty && transport.attempts == [0: 1, 1: 3, 2: 1] &&
                      controller.pages.count == 3 && initial.count == 3 &&
                      controller.pages[0] == initial[0] && controller.pages[2] == initial[2]),
                Check("调度上限三路，瞬态失败后先排空再单路重试", try await verifyScheduling())
            ]
        case .cache:
            let expected = controller.pages
            let coldPDF = pdf(controller)
            let reopened = AIRestoration(exportsDirectory: root.appending(path: "reopened"))
            defer { reopened.reset() }
            await reopened.open(identity, sources: sources, cache: AIRestoreCache(root: cacheRoot), style: .standard)
            try await waitFor(reopened)
            let warmPDF = pdf(reopened)
            checks += [
                Check("跨实例缓存命中，HTML 草稿保持一致", expected.count == 1 && expected[0]?.html != nil && reopened.pages == expected),
                Check("跨实例 PDF 页文字与尺寸一致", equivalent(coldPDF, warmPDF)),
                Check("跨实例重开未发模型请求", transport.attempts == [0: 1])
            ]
            let renders = reopened.webRenders
            try await start(all, using: reopened)
            checks.append(Check("缓存页重复生成不发请求、不重新排版",
                                transport.attempts == [0: 1] && reopened.webRenders == renders &&
                                equivalent(warmPDF, pdf(reopened))))
        case .quality, .book:
            checks.append(Check("成功页各请求一次", controller.failures.isEmpty &&
                                transport.attempts == Dictionary(uniqueKeysWithValues: sources.indices.map { ($0, 1) })))
        }
        checks.append(Check("无意外请求、排版或存储错误", transport.unexpected == 0 && errors.isEmpty && controller.renderError == nil))
        return EvalEvidence(pages: controller.pages, pdf: pdf(controller),
                            canvases: try sources.map { try AIHTMLPage.canvas(for: $0.imageURL) },
                            scales: controller.fitScales, checks: checks,
                            mockRequests: transport.attempts.values.reduce(transport.unexpected, +))
    }

    static func live(_ pages: [GoldenPage], root: URL, configuration: LiveProvider) async throws -> EvalEvidence {
        // Only the live dispatch path constructs a real transport. No keychain or
        // default provider settings are consulted in either mode.
        let client = VisionAPIClient()
        let renderer = AIHTMLRenderer(directory: root.appending(path: "renderer"))
        defer { renderer.tearDown() }
        let provider = configuration.provider
        var restored: [AIRestoredPage?] = []
        var sourceCanvases: [CGSize] = []
        var documents: [PDFDocument] = []
        var scales: [Int: Double] = [:]
        var checks: [Check] = []
        for (index, golden) in pages.enumerated() {
            let url = root.appending(path: "scan-\(index).png")
            try write(try scan(golden), to: url)
            let size = try AIHTMLPage.canvas(for: url)
            let reference = try AIHTMLPage.parse(golden.sourceHTML ?? golden.reply)
            let sourceCrops = try await AIHTMLPage.cropImages(reference.crops, from: url)
            let portrait = try await renderer.render(
                html: reference.document(canvas: size, appearance: .init(paper: .warm), imageData: sourceCrops),
                canvas: size
            )
            guard let referencePage = PDFDocument(data: portrait.pdf)?.page(at: 0)?.pageRef else {
                throw EvalError("合成印刷底稿生成失败")
            }
            try write(try scan(golden, reference: referencePage), to: url)
            sourceCanvases.append(size)
            do {
                let page = try await AIRestorePipeline.restoreHTML(url: url, savedOCR: recognition(golden), client: client,
                                                                    provider: provider, modelID: configuration.model,
                                                                    key: configuration.key)
                restored.append(page)
                guard let html = page.html else {
                    checks.append(Check("第 \(index + 1) 页返回了本机图像回退", false))
                    continue
                }
                let images = try await AIHTMLPage.cropImages(html.crops, from: url)
                let result = try await renderer.render(html: html.document(canvas: size, appearance: .init(paper: .warm),
                                                                            imageData: images), canvas: size)
                guard let pdf = PDFDocument(data: result.pdf), pdf.pageCount == 1 else {
                    checks.append(Check("第 \(index + 1) 页单页排版", false))
                    continue
                }
                documents.append(pdf)
                scales[index] = result.scale
                checks.append(Check("第 \(index + 1) 页模型与排版成功", true))
            } catch {
                if restored.count == index { restored.append(nil) }
                checks.append(Check("第 \(index + 1) 页：\(error.localizedDescription)", false))
            }
        }
        let output = root.appending(path: "result.pdf")
        var pdf: PDFDocument?
        if documents.count == pages.count {
            try AIHTMLRenderer.assemble(documents.compactMap { $0.page(at: 0) }, to: output)
            pdf = PDFDocument(url: output)
        }
        return EvalEvidence(pages: restored, pdf: pdf, canvases: sourceCanvases, scales: scales,
                            checks: checks, mockRequests: 0)
    }

    private static func waitFor(_ controller: AIRestoration) async throws {
        let deadline = ContinuousClock.now + .seconds(45)
        while controller.working || controller.rendering {
            if ContinuousClock.now >= deadline {
                controller.stop()
                throw EvalError("本机还原或 WebKit 超过 45 秒")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func pdf(_ controller: AIRestoration) -> PDFDocument? {
        guard let url = controller.artifact?.files.urls.first else { return nil }
        return PDFDocument(url: url)
    }

    private static func equivalent(_ first: PDFDocument?, _ second: PDFDocument?) -> Bool {
        guard let first, let second, first.pageCount > 0, first.pageCount == second.pageCount else { return false }
        return (0..<first.pageCount).allSatisfy { index in
            guard let a = first.page(at: index), let b = second.page(at: index),
                  let text = a.string, !text.isEmpty else { return false }
            return b.string == text && a.bounds(for: .mediaBox) == b.bounds(for: .mediaBox)
        }
    }

    private static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw EvalError("无法生成合成扫描页")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw EvalError("无法保存合成扫描页") }
    }

    private static func recognition(_ page: GoldenPage) -> RecognizedText {
        let spacing = min(0.06, 0.80 / Double(max(1, page.text.count)))
        let lines = page.text.enumerated().map { index, text in
            RecognizedText.Line(text: text,
                                boundingBox: CGRect(x: 0.08, y: 0.94 - Double(index) * spacing,
                                                    width: 0.81, height: spacing * 0.65),
                                confidence: 1)
        }
        return RecognizedText(lines: lines, isCanonicalBookOCR: true)
    }

    private static func scan(_ page: GoldenPage, reference: CGPDFPage? = nil) throws -> CGImage {
        guard let context = CGContext(data: nil, width: page.width, height: page.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw EvalError("无法分配合成扫描页")
        }
        let bounds = CGRect(x: 0, y: 0, width: page.width, height: page.height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        if let reference {
            context.saveGState()
            context.concatenate(reference.getDrawingTransform(.mediaBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(reference)
            context.restoreGState()
        } else {
            let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 21, nil)
            let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
            for line in recognition(page).lines {
                let run = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: attributes))
                context.textPosition = CGPoint(x: line.boundingBox.minX * bounds.width, y: line.boundingBox.minY * bounds.height)
                CTLineDraw(run, context)
            }
        }
        if reference == nil && page.requiresCropImage == true {
            context.setFillColor(red: 0.13, green: 0.34, blue: 0.46, alpha: 1)
            context.fillEllipse(in: CGRect(x: bounds.width * 0.18, y: bounds.height * 0.44,
                                           width: bounds.width * 0.26, height: bounds.height * 0.15))
        }
        guard let image = context.makeImage() else { throw EvalError("无法读取合成扫描页") }
        return image
    }

    private static func verifyScheduling() async throws -> Bool {
        let probe = SchedulingProbe()
        var slow = 0
        var output: Set<Int> = []
        let page = AIRestoredPage(html: try AIHTMLPage.parse("<article><p>调度样页</p></article>"))
        try await AIRestoration.process([0, 1, 2, 3], backoff: .zero, onSlow: {
            slow += 1
            Task { await probe.markSlow() }
        }, restore: { index in
            try await probe.restore(index, page: page)
        }, onResult: { index, result in
            _ = try result.get()
            output.insert(index)
        })
        let ok = await probe.passed
        return slow == 1 && output == [0, 1, 2, 3] && ok
    }
}

/// Measures simultaneous jobs at the production scheduler’s restore boundary.
private actor SchedulingProbe {
    private var attempts: [Int: Int] = [:]
    private var active = 0
    private var peak = 0
    private var overlappingRetry = false
    private var slow = false

    func markSlow() { slow = true }

    var passed: Bool { peak == 3 && !overlappingRetry && attempts == [0: 2, 1: 1, 2: 1, 3: 1] }

    func restore(_ index: Int, page: AIRestoredPage) async throws -> AIRestoredPage {
        attempts[index, default: 0] += 1
        let initial = index < 3 && attempts[index] == 1
        active += 1
        peak = max(peak, active)
        if !initial && active > 1 { overlappingRetry = true }
        defer { active -= 1 }
        if initial {
            // A bounded rendezvous makes reduced parallelism fail without hanging
            // and holds the other two jobs open until the rate limit is observed.
            let deadline = ContinuousClock.now + .milliseconds(500)
            while attempts.keys.filter({ $0 < 3 }).count < 3 && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            if index == 0 { throw VisionAPIError.rateLimit }
            while !slow && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        return page
    }
}
#endif
