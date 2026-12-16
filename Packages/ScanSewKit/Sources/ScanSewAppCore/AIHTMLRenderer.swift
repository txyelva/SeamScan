import Foundation
import PDFKit
import ScanKit
import WebKit

/// Renders sanitized AI page HTML into true vector PDF pages with an offline, script-free `WKWebView`.
///
/// Defense in depth on top of `HTMLSanitizer`:
/// - page JavaScript is disabled (`allowsContentJavaScript = false`); only the app's own fit script runs,
///   in the isolated client content world;
/// - a content rule list blocks every URL except the page's own `file:` resources and inline `data:` images;
/// - navigation other than the page itself is cancelled, and new windows are never created;
/// - a non-persistent data store keeps no cookies, cache or storage;
/// - the page pins a strict Content-Security-Policy.
@MainActor
public final class AIHTMLRenderer: NSObject, WKNavigationDelegate, WKUIDelegate {
    public struct Page {
        public let pdf: Data
        /// 1 when the HTML fit; below 1 when it was gently scaled back into one page.
        public let scale: Double
    }

    public enum RenderError: LocalizedError {
        case loadFailed, pdfFailed
        public var errorDescription: String? { "无法在本机排版 AI 还原页。请重试或切换本地复刻。" }
    }

    private let directory: URL
    private var webView: WKWebView?
    private var loading: CheckedContinuation<Void, any Error>?
    private var allowedURL: URL?
    private var fontsReady = false
    /// Requests the renderer refused (tests and the acceptance report read this).
    public private(set) var blockedRequests = 0

    public init(directory: URL = URL.cachesDirectory.appending(path: "AIHTMLRender", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    public func render(html: String, canvas: CGSize) async throws -> Page {
        let view = try await prepare()
        let file = directory.appending(path: "page-\(UUID().uuidString).html")
        try await Task.detached { try Data(html.utf8).write(to: file, options: .atomic) }.value
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()

        view.frame = CGRect(origin: .zero, size: canvas)
        allowedURL = file
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            loading?.resume(throwing: CancellationError())
            loading = continuation
            view.loadFileURL(file, allowingReadAccessTo: directory)
        }
        try Task.checkCancellation()
        let fitted = try await view.callAsyncJavaScript(AIHTMLPage.fitScript(canvas: canvas), arguments: [:],
                                                        in: nil, contentWorld: .defaultClient)
        let scale = (fitted as? NSNumber)?.doubleValue ?? 1
        let configuration = WKPDFConfiguration()
        configuration.rect = CGRect(origin: .zero, size: canvas)
        let raw: Data
        do { raw = try await view.pdf(configuration: configuration) }
        catch { throw RenderError.pdfFailed }
        // WebKit can map shared ideograph glyphs to radicals; restore searchable code points.
        let pdf = try await Task.detached {
            #if os(macOS)
            guard let document = PDFDocument(data: raw), document.pageCount == 1,
                  let page = document.page(at: 0) else { throw RenderError.pdfFailed }
            let bounds = CGRect(origin: .zero, size: canvas)
            page.setBounds(bounds, for: .mediaBox)
            page.setBounds(bounds, for: .cropBox)
            guard let normalized = document.dataRepresentation() else { throw RenderError.pdfFailed }
            return PDFTextRepair.repairingRadicals(normalized).data
            #else
            return PDFTextRepair.repairingRadicals(raw).data
            #endif
        }.value
        allowedURL = nil
        try Task.checkCancellation()
        return Page(pdf: pdf, scale: scale)
    }

    public func tearDown() {
        loading?.resume(throwing: CancellationError())
        loading = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView = nil
    }

    private func prepare() async throws -> WKWebView {
        if !fontsReady {
            let fonts = directory.appending(path: "fonts", directoryHint: .isDirectory)
            try await Task.detached { try ReplicaTypeface.installFontFiles(in: fonts) }.value
            fontsReady = true
        }
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = false
        configuration.dataDetectorTypes = []
        #endif
        configuration.suppressesIncrementalRendering = true
        if let rules = try await Self.offlineRules() { configuration.userContentController.add(rules) }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 524), configuration: configuration)
        #if os(iOS)
        view.isOpaque = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.isScrollEnabled = false
        #endif
        view.navigationDelegate = self
        view.uiDelegate = self
        webView = view
        return view
    }

    private static func offlineRules() async throws -> WKContentRuleList? {
        let identifier = "ScanSewAIHTMLOffline-v1"
        let store = WKContentRuleListStore.default()
        if let existing = try? await store?.contentRuleList(forIdentifier: identifier) { return existing }
        let rules = """
        [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}},
         {"trigger":{"url-filter":"^data:image/"},"action":{"type":"ignore-previous-rules"}},
         {"trigger":{"url-filter":"^about:blank"},"action":{"type":"ignore-previous-rules"}}]
        """
        return try await store?.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules)
    }

    // MARK: WKNavigationDelegate

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if let allowedURL, url.isFileURL, url.standardizedFileURL.path == allowedURL.standardizedFileURL.path,
           navigationAction.targetFrame?.isMainFrame == true {
            return .allow
        }
        if url.absoluteString == "about:blank" { return .allow }
        blockedRequests += 1
        return .cancel
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading?.resume()
        loading = nil
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        loading?.resume(throwing: RenderError.loadFailed)
        loading = nil
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        loading?.resume(throwing: RenderError.loadFailed)
        loading = nil
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading?.resume(throwing: RenderError.loadFailed)
        loading = nil
        tearDown()
    }

    // MARK: WKUIDelegate

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        blockedRequests += 1
        return nil
    }
}

extension AIHTMLRenderer {
    /// One PDF page per scan page, in order. Vector pages stay vector; PDFKit copies pages as-is.
    public static func assemble(_ pages: [PDFPage], to url: URL) throws {
        let document = PDFDocument()
        for (index, page) in pages.enumerated() {
            guard let copy = page.copy() as? PDFPage else { throw RenderError.pdfFailed }
            document.insert(copy, at: index)
        }
        guard document.pageCount == pages.count, let data = document.dataRepresentation() else { throw RenderError.pdfFailed }
        try PDFTextRepair.repairingRadicals(data).data.write(to: url, options: .atomic)
    }
}
