import ScanSewAppCore
import LibraryKit
import ScanKit
import SharedKit
import Testing
import UIKit
@testable import ScanSew

/// 审片页的整页修整（去手指 · 净边、自动摆正）：一键开关、应用到全部页、预览即保存结果、裁边仍是完整原图、文字框对齐
@MainActor
struct PagePolishReviewTests {
    @Test("默认两项都开；一键关掉这一页；「应用到全部页」把设置同步到每一页，滤镜各自保留")
    func togglesAndAppliesToAllPages() throws {
        let image = Self.page(width: 600, height: 840, angle: 0)
        let model = ScanReviewModel(pageCount: 3, defaultFilter: .enhanced) { _ in image }
        #expect(model.pages.allSatisfy { $0.processing.clearsEdges && $0.processing.straightens })
        #expect(model.pages.allSatisfy { $0.processing.polishOptions == PagePolish.Options(cleanEdges: true, straighten: true) })

        model.setFilter(.grayscale, forPageAt: 2)
        model.setEdgeCleanup(false, forPageAt: 1)
        #expect(!model.pages[1].processing.shouldClearEdges && model.pages[1].processing.shouldStraighten)
        #expect(model.pages[0].processing.shouldClearEdges)

        model.applyPolishToAllPages(from: 1)
        #expect(model.pages.allSatisfy { !$0.processing.clearsEdges && $0.processing.straightens })
        #expect(model.pages.map(\.processing.filter) == [.enhanced, .enhanced, .grayscale])
        #expect(model.notice?.contains("全部 3 页") == true)

        model.setStraighten(false, forPageAt: 0)
        #expect(model.notice == nil)
        #expect(model.pages[0].processing.polishOptions == nil, "两项都关时不修整")

        // 原图滤镜：什么都不做
        model.setEdgeCleanup(true, forPageAt: 0)
        model.setStraighten(true, forPageAt: 0)
        model.setFilter(.original, forPageAt: 0)
        #expect(model.pages[0].processing.polishOptions == nil)
    }

    @Test("预览就是保存结果：审片 1200 px 预览和全分辨率保存的页同样摆正、同样裁边")
    func previewMatchesSavedPage() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(inMemory: true, rootDirectory: root)
        let ocr = ScanOCR(library: library, recognizer: MarkerRecognizer())
        let original = Self.page(width: 2400, height: 3360, angle: 4, thumb: true)
        let model = ScanReviewModel(pageCount: 1, defaultFilter: .enhanced) { _ in original }

        let preview = try await model.preview(for: model.pages[0], using: CoreImageEnhancer())
        let shown = try #require(preview.image.cgImage)
        #expect(!preview.needsRetake, "页边拇指不阻断保存")
        let skew = try #require(PagePolish().measureSkew(shown))
        #expect(abs(skew.degrees) < 0.5, "预览残余倾角 \(skew.degrees)°")

        let saved = await model.save(to: library, enhancer: CoreImageEnhancer(), ocr: ocr)
        try #require(saved, "\(model.errorMessage ?? "")")
        let document = try #require(try library.search("").first)
        let page = try #require(document.orderedPages.first)
        let stored = try ImageFile.load(library.url(forRelativePath: try #require(page.processedImagePath)))

        // 同样的画面：比例一致、缩到预览大小后逐像素接近
        let ratio = (Double(stored.width) / Double(stored.height)) / (Double(shown.width) / Double(shown.height))
        #expect(abs(ratio - 1) < 0.01, "保存 \(stored.width)×\(stored.height) / 预览 \(shown.width)×\(shown.height)")
        #expect(abs(Double(stored.width) / Double(shown.width) - 3360.0 / 1200) < 0.05)
        // 滤镜本身在 1200 px 和全分辨率上就有一点差别：修整不应当再多出差别（同一个原图关掉修整做对照）。
        // 缩到 200 px 宽再比：两种分辨率下重采样的笔画锐度不同，位置、裁边、摆正角度不同才会留下差别
        let difference = try Self.meanDifference(stored, shown, width: 200)
        let plainModel = ScanReviewModel(pageCount: 1, defaultFilter: .enhanced) { _ in original }
        plainModel.setEdgeCleanup(false, forPageAt: 0)
        plainModel.setStraighten(false, forPageAt: 0)
        let plainPreview = try #require(try await plainModel.preview(for: plainModel.pages[0], using: CoreImageEnhancer()).image.cgImage)
        let plainFull = try CoreImageEnhancer().apply(.enhanced, to: try #require(original.cgImage))
        let baseline = try Self.meanDifference(plainFull, plainPreview, width: 200)
        #expect(difference <= baseline + 2, "保存与预览的平均差 \(difference)，滤镜本身 \(baseline)")
        let storedSkew = try #require(PagePolish().measureSkew(stored))
        #expect(abs(storedSkew.degrees - skew.degrees) < 0.2, "保存 \(storedSkew.degrees)° / 预览 \(skew.degrees)°")
        try await waitUntilIdle(ocr, document.id)
    }

    @Test("裁边编辑器仍然拿到完整原图（没摆正、没裁、没补纸），关掉修整后预览就是原来的样子")
    func cropEditorKeepsFullOriginal() async throws {
        let original = Self.page(width: 900, height: 1260, angle: 5, thumb: true)
        let model = ScanReviewModel(pageCount: 1, defaultFilter: .enhanced) { _ in original }
        let page = model.pages[0]
        let full = try #require(try await model.fullOriginal(for: page).cgImage)
        #expect(full.width == 900 && full.height == 1260)
        #expect(model.cropGeometry(for: page).quad == .full)
        let source = try #require(original.cgImage)
        #expect(try Self.meanDifference(full, source) < 1, "裁边用的图应当就是原图")

        let polished = try #require(try await model.preview(for: page, using: CoreImageEnhancer()).image.cgImage)
        #expect(polished.width != 900 || polished.height != 1260, "默认应当摆正、裁掉手指那一边")
        model.setEdgeCleanup(false, forPageAt: 0)
        model.setStraighten(false, forPageAt: 0)
        // 预览缩到长边 1200：关掉修整后就是原图等比缩小
        let plain = try #require(try await model.preview(for: model.pages[0], using: CoreImageEnhancer()).image.cgImage)
        #expect(plain.height == 1200 && abs(plain.width - 857) <= 1, "\(plain.width)×\(plain.height)")
    }

    @Test("文字框对齐：识别在修整后的图上做，文字框落在显示的页面上（普通页、压平的书页误差 ≤ 3 px）")
    func recognizedBoxesLandOnDisplayedPage() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LibraryStore(inMemory: true, rootDirectory: root)
        let ocr = ScanOCR(library: library, recognizer: MarkerRecognizer())
        // 普通页（倾斜 + 手指）、弯曲的跨页（拆成两页、压平）
        // 标记放在页边空白里（不和正文笔画连在一起）
        let single = Self.page(width: 1100, height: 1540, angle: -4, thumb: true, marker: CGPoint(x: 60, y: 600))
        let spread = Self.withMarker(DewarpOCRTests.spread(curl: 0.03), at: CGPoint(x: 40, y: 620))
        let images = [single, spread]
        let model = ScanReviewModel(pageCount: 2, defaultFilter: .enhanced) { images[$0] }
        model.currentIndex = 1
        model.splitCurrentPageManually(model.pages[1], at: 0.5)
        try #require(model.pages.count == 3)
        let saved = await model.save(to: library, enhancer: CoreImageEnhancer(), ocr: ocr)
        try #require(saved, "\(model.errorMessage ?? "")")
        let document = try #require(try library.search("").first)
        let deadline = ContinuousClock.now + .seconds(20)
        while ocr.isWorking(on: document.id) || document.pages.contains(where: { $0.recognizedText == nil }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        for index in [0, 1] {
            let page = document.orderedPages[index]
            let layout = try JSONDecoder().decode(RecognizedText.self, from: try #require(page.recognizedTextLayout))
            let box = try #require(layout.lines.first { $0.text == "标记" }?.boundingBox, "第 \(index + 1) 页没识别到标记")
            let shown = try ImageFile.load(library.url(forRelativePath: try #require(page.processedImagePath)))
            let actual = try #require(MarkerRecognizer.marker(in: shown), "显示的页上找不到标记")
            let predicted = CGPoint(x: box.midX * CGFloat(shown.width), y: (1 - box.midY) * CGFloat(shown.height))
            #expect(abs(predicted.x - actual.midX) <= 3 && abs(predicted.y - actual.midY) <= 3,
                    "第 \(index + 1) 页：文字框中心 \(predicted) ≠ 显示位置 (\(actual.midX), \(actual.midY))")
        }
    }

    // MARK: - 合成页

    /// 米黄纸上的中文正文，整体旋转 angle 度；可加左侧贴边的拇指、实心黑方块标记（未旋转时的坐标）
    static func page(width: Int, height: Int, angle: Double, thumb: Bool = false, marker: CGPoint? = nil) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: height)
        let s = CGFloat(width) / 1000
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIColor(red: 0.96, green: 0.93, blue: 0.85, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            cg.saveGState()
            cg.translateBy(x: size.width / 2, y: size.height / 2)
            cg.rotate(by: angle * .pi / 180)
            cg.translateBy(x: -size.width / 2, y: -size.height / 2)
            let text = "天刚亮时我沿着堤岸走到观测站昨夜的雨把石阶洗得发亮河水在桥洞下留下一道浅浅的印子我把刻度和时间记在纸上又翻"
            let font = UIFont.systemFont(ofSize: 34 * s)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor(white: 0.08, alpha: 1)]
            let chars = Array(text)
            for row in 0..<22 {
                let line = String((0..<21).map { chars[(row * 5 + $0) % chars.count] })
                (line as NSString).draw(at: CGPoint(x: 130 * s, y: (140 + CGFloat(row) * 56) * s), withAttributes: attributes)
            }
            if let marker {
                UIColor.black.setFill()
                cg.fill(CGRect(x: marker.x * s, y: marker.y * s, width: 30 * s, height: 30 * s))
            }
            cg.restoreGState()
            if thumb {
                cg.saveGState()
                cg.setShadow(offset: .zero, blur: 14 * s, color: UIColor(white: 0.2, alpha: 0.7).cgColor)
                cg.setStrokeColor(UIColor(red: 0.87, green: 0.64, blue: 0.53, alpha: 1).cgColor)
                cg.setLineWidth(74 * s)
                cg.setLineCap(.round)
                cg.move(to: CGPoint(x: -60 * s, y: 1150 * s))
                cg.addLine(to: CGPoint(x: 80 * s, y: 1110 * s))
                cg.strokePath()
                cg.restoreGState()
            }
        }
    }

    static func withMarker(_ image: UIImage, at point: CGPoint) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            image.draw(at: .zero)
            UIColor.black.setFill()
            context.fill(CGRect(x: point.x, y: point.y, width: 30, height: 30))
        }
    }

    /// 两张图按面积平均缩到同样的格子后的平均亮度差（0...255）。按面积平均不会因为缩小倍数不同而混叠
    static func meanDifference(_ a: CGImage, _ b: CGImage, width: Int = 400) throws -> Double {
        let w = min(a.width, b.width, width), h = Int(Double(w) * Double(b.height) / Double(b.width))
        func cells(_ image: CGImage) throws -> [Double] {
            let iw = image.width, ih = image.height
            var pixels = [UInt8](repeating: 0, count: iw * ih)
            let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let ctx = CGContext(data: buffer.baseAddress, width: iw, height: ih, bitsPerComponent: 8, bytesPerRow: iw,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                else { return false }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: iw, height: ih))
                return true
            }
            try #require(ok)
            var sums = [Double](repeating: 0, count: w * h), counts = [Double](repeating: 0, count: w * h)
            for y in 0..<ih {
                let cy = min(h - 1, y * h / ih)
                for x in 0..<iw {
                    let c = cy * w + min(w - 1, x * w / iw)
                    sums[c] += Double(pixels[y * iw + x]); counts[c] += 1
                }
            }
            return zip(sums, counts).map { $0 / max(1, $1) }
        }
        let pa = try cells(a), pb = try cells(b)
        return zip(pa, pb).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(w * h)
    }

    private func waitUntilIdle(_ ocr: ScanOCR, _ id: UUID) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ocr.isWorking(on: id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// 「识别」= 找到图上的实心黑方块，按 Vision 的归一化坐标（原点左下）返回它的框
    nonisolated struct MarkerRecognizer: TextRecognizing {
        func recognize(_ image: CGImage, languages: [String]) async throws -> RecognizedText {
            guard let rect = Self.marker(in: image) else { return .empty }
            let w = CGFloat(image.width), h = CGFloat(image.height)
            let box = CGRect(x: rect.minX / w, y: 1 - rect.maxY / h, width: rect.width / w, height: rect.height / h)
            return RecognizedText(lines: [.init(text: "标记", boundingBox: box, confidence: 1)])
        }

        /// 实心黑方块（像素，原点左上）：深色连通块里面积够大、几乎填满外接框的那个
        static func marker(in image: CGImage) -> CGRect? {
            let w = image.width, h = image.height
            var pixels = [UInt8](repeating: 0, count: w * h)
            let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                else { return false }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            var seen = [Bool](repeating: false, count: w * h)
            var best: (CGRect, Int)?
            for start in 0..<(w * h) where pixels[start] < 70 && !seen[start] {
                var stack = [start], count = 0
                var minX = w, minY = h, maxX = 0, maxY = 0
                seen[start] = true
                while let i = stack.popLast() {
                    count += 1
                    let x = i % w, y = i / w
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    for j in [i - 1, i + 1, i - w, i + w] where j >= 0 && j < w * h && !seen[j] && pixels[j] < 70 {
                        if (j == i - 1 && x == 0) || (j == i + 1 && x == w - 1) { continue }
                        seen[j] = true
                        stack.append(j)
                    }
                }
                let bw = maxX - minX + 1, bh = maxY - minY + 1
                guard count >= 200, Double(count) >= Double(bw * bh) * 0.8, (0.6...1.6).contains(Double(bw) / Double(bh)) else { continue }
                if best == nil || count > best!.1 { best = (CGRect(x: minX, y: minY, width: bw, height: bh), count) }
            }
            return best?.0
        }
    }
}
