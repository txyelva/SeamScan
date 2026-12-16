import Foundation
import Observation
import PDFKit
import ScanKit
import SharedKit

@Observable
public final class AIRestoration {
    public struct Request: Identifiable {
        public let id = UUID()
        public let provider: VisionProvider
        public let model: VisionModel
        public let indices: Set<Int>

        public init(provider: VisionProvider, model: VisionModel, indices: Set<Int>) {
            self.provider = provider
            self.model = model
            self.indices = indices
        }
    }

    public private(set) var pages: [AIRestoredPage?] = []
    public private(set) var failures: [Int: String] = [:]
    public private(set) var progress: (completed: Int, total: Int)?
    public private(set) var startedAt: Date?
    public private(set) var stage = "准备页面"
    public private(set) var artifact: EbookArtifact?
    public private(set) var renderedStyle: ReflowStyle?
    public private(set) var renderError: String?
    public private(set) var rendering = false
    public private(set) var working = false
    /// Increments after a generation run that produced at least one new page. The view switches to AI.
    public private(set) var completedRuns = 0
    /// Set when a model answered that it cannot read images. The view offers another model.
    public var rejectedModel: Request?
    /// Fit scale per page from the last render (1 = no overflow). Read by tests and acceptance.
    public private(set) var fitScales: [Int: Double] = [:]
    /// Pages actually laid out by WebKit (cache misses). Tests use it to prove edits re-render one page.
    public private(set) var webRenders = 0
    private var draft: AIRestoreCache.Draft?
    private var renderer: AIHTMLRenderer?
    private var pageCache: [PageRenderKey: Data] = [:]
    private var keys: [AIRestoreCacheKey?] = []
    private var cacheGeneration: UUID?
    private var baseReplica: ReflowBook?
    private var run: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var sourceVersion = UUID()
    private var renderVersion = UUID()
    private var opened: EbookKey?
    private let exportsDirectory: URL?

    public init(exportsDirectory: URL? = nil) { self.exportsDirectory = exportsDirectory }

    public static let edition = AIHTMLPage.edition

    private struct PageRenderKey: Hashable {
        let source: URL
        let page: AIRestoredPage
        let paper: ReflowStyle.Paper

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.source == rhs.source && lhs.paper == rhs.paper && lhs.page == rhs.page
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(source)
            hasher.combine(paper)
            hasher.combine(page.html?.html)
            hasher.combine(page.html?.css)
        }
    }

    public var hasPages: Bool { pages.contains { $0 != nil } }

    /// Reading text of one page when the AI edition has it.
    public func plainText(at index: Int) -> String? {
        guard pages.indices.contains(index), let text = pages[index]?.plainText,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
    public var providerID: UUID? { draft?.providerID }
    public var modelID: String? { draft?.modelID }

    public func reset() {
        stop()
        opened = nil
        draft = nil
        keys = []
        cacheGeneration = nil
        baseReplica = nil
        pages = []
        failures = [:]
        artifact = nil
        renderedStyle = nil
        renderError = nil
        pageCache = [:]
        fitScales = [:]
        rejectedModel = nil
        renderer?.tearDown()
        renderer = nil
    }

    public func stop() {
        sourceVersion = UUID()
        renderVersion = UUID()
        run?.cancel()
        run = nil
        renderTask?.cancel()
        renderTask = nil
        progress = nil
        working = false
        rendering = false
    }

    public func open(_ identity: EbookKey, sources: [ScanExportPage],
              cache: AIRestoreCache, style: ReflowStyle) async {
        guard opened != identity else { return }
        reset()
        let version = sourceVersion
        let generation = await cache.generation
        guard let saved = await cache.draft(documentID: identity.documentID) else { return }
        let snapshot = await read(sources, draft: saved, cache: cache)
        guard await cache.generation == generation, !Task.isCancelled, version == sourceVersion else { return }
        opened = identity
        cacheGeneration = generation
        draft = saved
        pages = snapshot.pages
        keys = snapshot.keys
        render(identity, sources: sources, style: style)
    }

    public func start(_ request: Request, rerun: Bool = false, identity: EbookKey, sources: [ScanExportPage],
               store: AIProviderStore, style: ReflowStyle, onError: @escaping (String) -> Void) {
        let indices = request.indices.filter { sources.indices.contains($0) }.sorted()
        guard !working, !indices.isEmpty else { return }
        let credential: String
        do { credential = try store.key(for: request.provider.id) }
        catch { onError(error.localizedDescription); return }
        let cache = store.cache
        let version = UUID()
        sourceVersion = version
        working = true
        startedAt = .now
        stage = "准备页面"
        progress = (0, indices.count)
        run = Task {
            defer {
                if sourceVersion == version {
                    working = false
                    progress = nil
                    run = nil
                }
            }
            do {
                let generation = await cache.generation
                var nextDraft = await cache.draft(documentID: identity.documentID, providerID: request.provider.id,
                                                  modelID: request.model.id)
                    ?? .init(providerID: request.provider.id, modelID: request.model.id)
                let snapshot = await read(sources, draft: nextDraft, cache: cache, refreshing: Set(indices))
                try Task.checkCancellation()
                try await cache.save(nextDraft, documentID: identity.documentID, generation: generation)
                try Task.checkCancellation()
                if draft?.providerID != nextDraft.providerID || draft?.modelID != nextDraft.modelID {
                    failures = [:]
                    artifact = nil
                }
                opened = identity
                cacheGeneration = generation
                draft = nextDraft
                keys = snapshot.keys
                pages = snapshot.pages
                renderedStyle = nil
                let entries = snapshot.keys
                let client = store.client
                var pending = Set(indices)
                var produced = 0
                for index in indices {
                    failures[index] = nil
                    if pages[index] != nil && !rerun { pending.remove(index) }
                }
                progress = (indices.count - pending.count, indices.count)
                stage = "并发处理中"
                try await Self.process(pending.sorted(), onSlow: {
                    self.stage = "已降为单页处理"
                }, restore: { index in
                    guard let cacheKey = entries[index] else { throw VisionAPIError.invalidImage }
                    let source = sources[index]
                    let page = try await AIRestorePipeline.restoreHTML(
                        url: source.imageURL, savedOCR: source.recognizedText,
                        client: client, provider: request.provider, modelID: request.model.id, key: credential
                    )
                    guard try await AIRestorePipeline.pageHash(source.imageURL) == cacheKey.pageHash else {
                        throw VisionAPIError.invalidImage
                    }
                    return page
                }, onResult: { index, result in
                    try Task.checkCancellation()
                    switch result {
                    case .success(let page):
                        guard let cacheKey = entries[index] else { throw VisionAPIError.invalidImage }
                        try await cache.save(page, for: cacheKey, generation: generation)
                        if nextDraft.edits.removeValue(forKey: sources[index].id) != nil {
                            try await cache.save(nextDraft, documentID: identity.documentID, generation: generation)
                            self.draft = nextDraft
                        }
                        try Task.checkCancellation()
                        self.pages[index] = page
                        if !page.isArtwork { produced += 1 }
                    case .failure(let error):
                        self.failures[index] = error.localizedDescription
                        if (error as? VisionAPIError) == .unsupportedImage {
                            store.markVisionUnsupported(providerID: request.provider.id, modelID: request.model.id)
                            self.rejectedModel = .init(provider: request.provider, model: request.model,
                                                       indices: Set(indices))
                        }
                        if (error as? VisionAPIError)?.stopsRestoration == true {
                            for skipped in pending where skipped != index {
                                self.failures[skipped] = "已停止还原：\(error.localizedDescription)"
                            }
                        }
                    }
                    pending.remove(index)
                    self.progress = (indices.count - pending.count, indices.count)
                })
                if produced > 0 { completedRuns += 1 }
            } catch is CancellationError {
                // Completed pages already reside in the cache.
            } catch {
                onError("无法保存 AI 还原稿。请检查本机剩余空间。")
            }
            if sourceVersion == version {
                render(identity, sources: sources, style: style)
            }
        }
    }

    /// One retry per transient failure. Drain existing requests before sending retries
    /// or new pages at the lower concurrency.
    public static func process(
        _ indices: [Int], backoff: Duration = .milliseconds(900),
        onSlow: () -> Void,
        restore: @escaping @Sendable (Int) async throws -> AIRestoredPage,
        onResult: (Int, Result<AIRestoredPage, any Error>) async throws -> Void
    ) async throws {
        struct Job: Sendable {
            let index: Int
            var retry = false
        }
        try await withThrowingTaskGroup(of: (Job, Result<AIRestoredPage, any Error>).self) { group in
            var remaining = indices.map { Job(index: $0) }[...]
            var retries: [Job] = []
            var active = 0
            var limit = 3
            var resumeAt: ContinuousClock.Instant?
            while active > 0 || !remaining.isEmpty || !retries.isEmpty {
                try Task.checkCancellation()
                while active < limit, !remaining.isEmpty || !retries.isEmpty {
                    if let resumeAt, active == 0 { try await ContinuousClock().sleep(until: resumeAt) }
                    let job = retries.isEmpty ? remaining.removeFirst() : retries.removeFirst()
                    guard group.addTaskUnlessCancelled(operation: {
                        do { return (job, .success(try await restore(job.index))) }
                        catch { return (job, .failure(error)) }
                    }) else { throw CancellationError() }
                    active += 1
                }
                guard let (job, result) = try await group.next() else { break }
                active -= 1
                try Task.checkCancellation()
                if case let .failure(error) = result, let vision = error as? VisionAPIError {
                    if vision.stopsRestoration {
                        group.cancelAll()
                        try await onResult(job.index, result)
                        return
                    }
                    if vision.canRetryRestoration {
                        if limit != 1 {
                            limit = 1
                            onSlow()
                        }
                        resumeAt = .now + backoff
                        if !job.retry {
                            retries.append(Job(index: job.index, retry: true))
                            continue
                        }
                    }
                }
                try await onResult(job.index, result)
            }
        }
    }

    public func cancelGeneration() { run?.cancel() }

    public func save(_ newPages: [AIRestoredPage?], pageIDs: [UUID], identity: EbookKey,
              sources: [ScanExportPage], style: ReflowStyle, cache: AIRestoreCache) async throws {
        guard !working, opened == identity, var draft, let generation = cacheGeneration,
              newPages.count == pages.count else {
            throw AIRestoreError.invalidDraft
        }
        let version = sourceVersion
        for index in newPages.indices where newPages[index] != pages[index] {
            guard let page = newPages[index], let previous = pages[index], let key = keys[index],
                  pageIDs.indices.contains(index), Self.isProofread(page, of: previous) else {
                throw AIRestoreError.invalidDraft
            }
            draft.edits[pageIDs[index]] = .init(key: key, page: try page.validated())
        }
        try await cache.save(draft, documentID: identity.documentID, generation: generation)
        guard sourceVersion == version else { throw CancellationError() }
        self.draft = draft
        pages = newPages
        render(identity, sources: sources, style: style)
    }

    /// Proofreading may change text only: same page kind, same HTML blocks or the same physical lines.
    public static func isProofread(_ page: AIRestoredPage, of previous: AIRestoredPage) -> Bool {
        if let html = page.html, let old = previous.html {
            return html.segments.map(\.id) == old.segments.map(\.id) && html.crops == old.crops && html.css == old.css
        }
        if let revised = page.replica, let old = previous.replica, page.html == nil, previous.html == nil {
            return revised.lines.map(\.original) == old.lines.map(\.original) &&
                revised.lines.map(\.box) == old.lines.map(\.box) && page.artwork == previous.artwork
        }
        return false
    }

    public func render(_ identity: EbookKey, sources: [ScanExportPage], style: ReflowStyle) {
        guard opened == identity, hasPages else { return }
        renderTask?.cancel()
        let version = UUID()
        renderVersion = version
        let drafts = pages
        let urls = sources.map(\.imageURL)
        rendering = true
        renderedStyle = nil
        renderError = nil
        renderTask = Task {
            defer {
                if renderVersion == version {
                    rendering = false
                    renderTask = nil
                }
            }
            do {
                var output: [PDFPage?] = Array(repeating: nil, count: drafts.count)
                var holders: [PDFDocument] = []
                var scales: [Int: Double] = [:]
                // Pages without an HTML edition fall back to the offline line replica (legacy cache or pending pages).
                let fallback = drafts.indices.filter { drafts[$0]?.html == nil && drafts[$0]?.isArtwork != true }
                if !fallback.isEmpty {
                    let base: ReflowBook
                    if let baseReplica {
                        base = baseReplica
                    } else {
                        base = try await ReflowPipeline().prepareReplica(sources: urls,
                                                                           savedRecognition: { sources[$0].recognizedText })
                        try Task.checkCancellation()
                        guard renderVersion == version else { return }
                        baseReplica = base
                    }
                    let book = try base.applyingReplicaCorrections(drafts.map { $0?.html == nil ? $0 : nil })
                    let scratch = URL.temporaryDirectory.appending(path: "ai-replica-\(UUID().uuidString).pdf")
                    defer { try? FileManager.default.removeItem(at: scratch) }
                    _ = try await book.write(to: scratch, style: style)
                    guard let replica = PDFDocument(url: scratch), replica.pageCount == drafts.count else {
                        throw AIHTMLRenderer.RenderError.pdfFailed
                    }
                    holders.append(replica)
                    for index in fallback { output[index] = replica.page(at: index) }
                }
                for index in drafts.indices where output[index] == nil {
                    try Task.checkCancellation()
                    guard renderVersion == version, let page = drafts[index] else { return }
                    let key = PageRenderKey(source: urls[index], page: page, paper: style.paper)
                    let data: Data
                    if let cached = pageCache[key] {
                        data = cached
                        scales[index] = fitScales[index] ?? 1
                    } else if page.isArtwork {
                        data = try await AIHTMLPage.artworkPDF(urls[index])
                    } else if let html = page.html {
                        let canvas = try AIHTMLPage.canvas(for: urls[index])
                        let images = try await AIHTMLPage.cropImages(html.crops, from: urls[index])
                        let renderer = self.renderer ?? AIHTMLRenderer()
                        self.renderer = renderer
                        let result = try await renderer.render(
                            html: html.document(canvas: canvas, appearance: .init(paper: style.paper), imageData: images),
                            canvas: canvas
                        )
                        data = result.pdf
                        scales[index] = result.scale
                        webRenders += 1
                    } else {
                        throw AIHTMLRenderer.RenderError.pdfFailed
                    }
                    guard renderVersion == version else { return }
                    pageCache[key] = data
                    guard let document = PDFDocument(data: data), document.pageCount == 1 else {
                        throw AIHTMLRenderer.RenderError.pdfFailed
                    }
                    holders.append(document)
                    output[index] = document.page(at: 0)
                }
                let result = try await Self.write(output.compactMap { $0 }, title: identity.title,
                                                  exportsDirectory: exportsDirectory)
                try Task.checkCancellation()
                guard renderVersion == version else { return }
                _ = holders
                artifact = result
                renderedStyle = style
                fitScales = scales
            } catch is CancellationError {
                return
            } catch {
                renderError = "无法排版 AI 还原稿。请检查剩余空间后重试。"
            }
        }
    }

    private static func write(_ pages: [PDFPage], title: String, exportsDirectory: URL?) async throws -> EbookArtifact {
        #if DEBUG
        let root = try exportsDirectory ?? AIRestoreDiagnostics.root?.appending(path: "exports") ?? AppGroup.url(for: .exports)
        #else
        let root = try exportsDirectory ?? AppGroup.url(for: .exports)
        #endif
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(ScanExport.safeName(title))-AI还原版.pdf")
        do {
            #if DEBUG
            let started = ContinuousClock.now
            #endif
            try AIHTMLRenderer.assemble(pages, to: url)
            #if DEBUG
            AIRestoreDiagnostics.recordPDF(url, isAI: true, duration: started.duration(to: .now))
            #endif
            return EbookArtifact(files: ScanExportFiles(folder: folder, urls: [url]),
                                 pageRanges: pages.indices.map { ($0 + 1)...($0 + 1) })
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func read(_ sources: [ScanExportPage], draft: AIRestoreCache.Draft,
                      cache: AIRestoreCache, refreshing: Set<Int> = []) async -> (pages: [AIRestoredPage?], keys: [AIRestoreCacheKey?]) {
        var pages: [AIRestoredPage?] = []
        var keys: [AIRestoreCacheKey?] = []
        for (index, source) in sources.enumerated() {
            guard !Task.isCancelled, let hash = try? await AIRestorePipeline.pageHash(source.imageURL) else {
                pages.append(nil)
                keys.append(nil)
                continue
            }
            let key = AIRestoreCacheKey(pageHash: hash, providerID: draft.providerID, modelID: draft.modelID,
                                        edition: Self.edition)
            let legacy = ["replica-v2", "replica-v1"].map {
                AIRestoreCacheKey(pageHash: hash, providerID: draft.providerID, modelID: draft.modelID, edition: $0)
            }
            keys.append(key)
            if let edit = draft.edits[source.id], edit.key == key, let page = try? edit.page.validated() {
                pages.append(page)
            } else if let page = await cache.page(for: key) {
                pages.append(page)
            } else if !refreshing.contains(index) {
                // Earlier builds: keep showing their replica until the page is regenerated.
                var found: AIRestoredPage?
                for old in legacy where found == nil {
                    if let edit = draft.edits[source.id], edit.key == old, let page = try? edit.page.validated() { found = page }
                    else { found = await cache.page(for: old) }
                }
                pages.append(found)
            } else {
                pages.append(nil)
            }
        }
        return (pages, keys)
    }
}
