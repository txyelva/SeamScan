#if DEBUG
import AppKit
import ImageIO
import LibraryKit
import ScanKit
import ScanSewAppCore

/// Isolated, opt-in preview input. All request URLs are intercepted, including edited endpoints.
enum MacM3Fixture {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--mac-m3-mock")
    static let root = FileManager.default.temporaryDirectory.appending(path: "ScanSew-M3-\(UUID())")
    static let provider = VisionProvider(name: "本机 Mock", group: .custom, baseURL: "https://scansew.invalid/v1",
                                         models: [VisionModel(id: "mock-vision")])

    static func makeStore() -> AIProviderStore {
        let store = AIProviderStore(defaults: UserDefaults(suiteName: "ScanSew.M3.Mock") ?? .standard,
                                    client: VisionAPIClient(mockResponse: MacM3Mock.response),
                                    cache: AIRestoreCache(root: root.appending(path: "AI")))
        store.installMacPreviewProvider(provider)
        return store
    }

    static func seed(_ library: LibraryStore) async throws {
        let samples = [
            ("纸页与城市", ["窗边的旧书", "细雨落在城市的屋檐。", "一本旧书摊在窗边，纸页留着光。", "裡外的风景沿着字行慢慢展开。"]),
            ("海港手记", ["海港手记", "清晨潮水涌上石阶。", "远处轮船越过沉默的灯塔。"]),
            ("山间植物札记", ["山间植物札记", "雨后松针落在湿润的泥土上。", "石阶旁的苔藓已经泛绿。"])
        ]
        for (sample, entry) in samples.enumerated() {
            let first = image(entry.1)
            let second = image(["第二页", "沿着纸页继续阅读。", "这是逐页校对的第二份底稿。"])
            guard let first, let second else { continue }
            let document = try await library.createDocument(title: entry.0, pageImages: sample == 0 ? [first, second] : [first])
            for (index, page) in document.orderedPages.enumerated() {
                let contents = index == 0 ? entry.1 : ["第二页", "沿着纸页继续阅读。", "这是逐页校对的第二份底稿。"]
                let lines: [RecognizedText.Line] = contents.enumerated().map { index, line in
                    .init(text: line, boundingBox: CGRect(x: 0.12, y: 0.83 - Double(index) * 0.095,
                                                         width: 0.75, height: 0.048), confidence: 1)
                }
                try library.saveRecognition(text: contents.joined(separator: "\n"),
                                            layout: JSONEncoder().encode(RecognizedText(lines: lines)), for: page)
            }
        }
    }

    private static func image(_ lines: [String]) -> CGImage? {
        let size = CGSize(width: 600, height: 800)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(calibratedRed: 0.95, green: 0.92, blue: 0.85, alpha: 1).setFill()
            rect.fill()
            for (index, line) in lines.enumerated() {
                let font = NSFont(name: "Songti SC", size: index == 0 ? 42 : 27) ?? .systemFont(ofSize: 27)
                (line as NSString).draw(at: CGPoint(x: 72, y: 660 - index * 76), withAttributes: [
                    .font: font, .foregroundColor: NSColor(calibratedWhite: 0.18, alpha: 1)
                ])
            }
            return true
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

private nonisolated enum MacM3Mock {
    static func response(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else {
            throw URLError(.badURL)
        }
        let payload: [String: Any]
        if url.path.hasSuffix("/models") {
            payload = ["data": [["id": "mock-vision"], ["id": "mock-vision-alternate"]]]
        } else {
            let input = Self.requestText(request)
            let html = input.contains("第二份底稿")
                ? "<h1>第二页</h1><p>沿着纸页继续阅读。</p><p>这是逐页校对的第二份底稿。</p>"
                : "<h1>窗边的旧书</h1><p>细雨落在城市的屋檐。</p><p>一本旧书摊在窗边，纸页留着光。</p><p>裡外的风景沿着字行慢慢展开。</p>"
            let content = Self.diagnosticColor(in: input) ?? html
            if url.path.hasSuffix("/messages") {
                payload = ["content": [["type": "text", "text": content]], "stop_reason": "end_turn"]
            } else {
                payload = ["choices": [["message": ["content": content], "finish_reason": "stop"]]]
            }
        }
        return (try JSONSerialization.data(withJSONObject: payload), response)
    }

    private static func requestText(_ request: URLRequest) -> String {
        String(decoding: request.httpBody ?? Data(), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
    }

    private static func diagnosticColor(in input: String) -> String? {
        let prefix = "data:image/png;base64,"
        guard input.contains("Reply RED, GREEN, or BLUE"),
              let start = input.range(of: prefix)?.upperBound, let end = input[start...].firstIndex(of: Character("\"")),
              let png = Data(base64Encoded: String(input[start..<end])),
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let pixel = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        if pixel[0] > pixel[1] && pixel[0] > pixel[2] { return "RED" }
        return pixel[1] > pixel[2] ? "GREEN" : "BLUE"
    }

}
#endif
