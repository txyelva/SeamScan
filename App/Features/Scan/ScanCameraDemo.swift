#if DEBUG
import CoreImage
import CoreImage.CIFilterBuiltins
import ScanKit
import UIKit

/// 仅供测试 / 模拟器验收的演示相机（Release 不编译）。启动参数：
/// - `-ScanSewCameraDemo`：没有相机时用演示帧代替（合成的摊开书本：左页全出血雪山插画、右页文字）
/// - `-ScanSewDemoImage /path/to/image.png`：回放本机验收图，文件由测试方放入 App 沙盒
/// - `-ScanSewOpenCamera`：启动后直接打开扫描相机
/// - `-ScanSewDemoSpread`：相机默认「书籍双页」
/// - `-ScanSewDemoReviewCrop`：演示相机自动拍一张后进入审片，并打开裁边（在完整原图上调整四角）
/// - `-ScanSewDemoPolish`：两张「床单上歪着拍的一页书，左下拇指压着页边」的照片直接进审片
///   （像从相册导入，没有检测四角；去手指 · 净边 / 自动摆正验收）；再加 `-ScanSewDemoPolishOff` 关掉第 1 页的两项修整，
///   加 `-ScanSewDemoApplyAll` 进审片后点一次「应用到全部页」
enum CameraDemo {
    private static var arguments: [String] { ProcessInfo.processInfo.arguments }
    static var isEnabled: Bool { arguments.contains("-ScanSewCameraDemo") }
    static var opensCameraOnLaunch: Bool { arguments.contains("-ScanSewOpenCamera") }
    static var initialMode: ScanCaptureMode { arguments.contains("-ScanSewDemoSpread") ? .bookSpread : .singlePage }
    static var opensReviewCrop: Bool { arguments.contains("-ScanSewDemoReviewCrop") }
    static var opensPolishReview: Bool { arguments.contains("-ScanSewDemoPolish") }
    static var polishOff: Bool { arguments.contains("-ScanSewDemoPolishOff") }
    static var appliesPolishToAll: Bool { arguments.contains("-ScanSewDemoApplyAll") }

    /// 床单（蓝白格子）上歪着拍的一页书：正文右下斜约 4°，左下拇指压在页边，右上角露出床单
    static func renderPolishScene(size: CGSize = CGSize(width: 1200, height: 1600)) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let ctx = context.cgContext
            UIColor(red: 0.92, green: 0.94, blue: 0.98, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.25, green: 0.42, blue: 0.80, alpha: 0.6).setFill()
            var x: CGFloat = 0
            while x < size.width { ctx.fill(CGRect(x: x, y: 0, width: 18, height: size.height)); x += 36 }
            var y: CGFloat = 0
            while y < size.height { ctx.fill(CGRect(x: 0, y: y, width: size.width, height: 18)); y += 36 }
            // 书页：几乎占满画面，转 4°（右上角、左下角露出床单）
            ctx.saveGState()
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.rotate(by: 4 * .pi / 180)
            let page = CGRect(x: -560, y: -760, width: 1120, height: 1560)
            UIColor(red: 0.97, green: 0.95, blue: 0.89, alpha: 1).setFill()
            ctx.fill(page)
            let text = "天刚亮时我沿着堤岸走到观测站昨夜的雨把石阶洗得发亮河水在桥洞下留下一道浅浅的印子我把刻度和时间记在纸上又翻到前一天的记录两行数"
            let chars = Array(text)
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 38),
                                                       .foregroundColor: UIColor(white: 0.1, alpha: 1)]
            ("第一章　河岸清晨观测记" as NSString).draw(at: CGPoint(x: -300, y: -650), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 52), .foregroundColor: UIColor(white: 0.08, alpha: 1),
            ])
            for row in 0..<20 {
                let line = String((0..<22).map { chars[(row * 7 + $0) % chars.count] })
                (line as NSString).draw(at: CGPoint(x: -440, y: -520 + CGFloat(row) * 60), withAttributes: body)
            }
            ("1" as NSString).draw(at: CGPoint(x: -10, y: 700), withAttributes: body)
            // 红印
            UIColor(red: 0.80, green: 0.12, blue: 0.12, alpha: 1).setFill()
            ctx.fill(CGRect(x: 380, y: -700, width: 70, height: 70))
            ctx.restoreGState()
            // 左下拇指（指缘阴影 + 指甲）
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 18, color: UIColor(white: 0.2, alpha: 0.7).cgColor)
            ctx.setStrokeColor(UIColor(red: 0.87, green: 0.64, blue: 0.53, alpha: 1).cgColor)
            ctx.setLineWidth(110)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: -80, y: 1560))
            ctx.addLine(to: CGPoint(x: 150, y: 1500))
            ctx.strokePath()
            ctx.restoreGState()
            UIColor(red: 0.95, green: 0.82, blue: 0.78, alpha: 1).setFill()
            ctx.fillEllipse(in: CGRect(x: 125, y: 1470, width: 60, height: 52))
        }.cgImage!
    }

    /// 合成的「手机竖拍摊开的书」，3:4。
    static func renderScene(size: CGSize = CGSize(width: 1200, height: 1600)) -> CGImage {
        let pageSize = CGSize(width: 700, height: 1000)
        let flat = UIGraphicsImageRenderer(size: CGSize(width: pageSize.width * 2, height: pageSize.height), format: {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true; return f
        }()).image { context in
            let ctx = context.cgContext
            // 右页：米白纸 + 目录文字
            UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: CGSize(width: pageSize.width * 2, height: pageSize.height)))
            UIColor(white: 0.18, alpha: 1).setFill()
            for row in 0..<18 {
                let y = 260 + CGFloat(row) * 38
                var x = pageSize.width + 110
                let end = pageSize.width + 110 + CGFloat(260 + (row * 53) % 180)
                while x < end { ctx.fill(CGRect(x: x, y: y, width: 18, height: 20)); x += 24 }
                ctx.fill(CGRect(x: pageSize.width + 560, y: y + 8, width: 28, height: 12))
            }
            UIColor(red: 0.55, green: 0.32, blue: 0.25, alpha: 1).setFill()
            ctx.fill(CGRect(x: pageSize.width + 290, y: 120, width: 120, height: 36))
            // 左页：全出血雪山插画（高对比斜线山脊 + 竖直的绳子）
            let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
                UIColor(red: 0.36, green: 0.55, blue: 0.84, alpha: 1).cgColor,
                UIColor(red: 0.78, green: 0.86, blue: 0.95, alpha: 1).cgColor,
            ] as CFArray, locations: [0, 1])!
            ctx.saveGState()
            ctx.clip(to: CGRect(origin: .zero, size: pageSize))
            ctx.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: pageSize.height), options: [])
            func poly(_ points: [CGPoint], _ color: UIColor) {
                color.setFill(); ctx.beginPath(); ctx.addLines(between: points); ctx.closePath(); ctx.fillPath()
            }
            poly([CGPoint(x: -60, y: 1000), CGPoint(x: 320, y: 180), CGPoint(x: 780, y: 1000)], UIColor(white: 0.26, alpha: 1))
            poly([CGPoint(x: 320, y: 180), CGPoint(x: 660, y: 760), CGPoint(x: 150, y: 900)], UIColor(white: 0.97, alpha: 1))
            poly([CGPoint(x: 0, y: 620), CGPoint(x: 420, y: 1000), CGPoint(x: 0, y: 1000)], UIColor(white: 0.93, alpha: 1))
            UIColor(red: 0.85, green: 0.35, blue: 0.2, alpha: 1).setFill()
            ctx.fill(CGRect(x: 380, y: 450, width: 56, height: 160))
            UIColor(white: 0.15, alpha: 1).setFill()
            ctx.fill(CGRect(x: 210, y: 0, width: 4, height: pageSize.height))
            ctx.restoreGState()
            // 中缝阴影
            let shadow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
                UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.1).cgColor, UIColor(white: 0, alpha: 0.3).cgColor,
            ] as CFArray, locations: [0, 0.75, 1])!
            let gx = pageSize.width
            ctx.drawLinearGradient(shadow, start: CGPoint(x: gx - 80, y: 0), end: CGPoint(x: gx, y: 0), options: [])
            ctx.drawLinearGradient(shadow, start: CGPoint(x: gx + 80, y: 0), end: CGPoint(x: gx, y: 0), options: [])
        }
        // 桌面：木纹
        let desk = UIGraphicsImageRenderer(size: size, format: {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true; return f
        }()).image { context in
            UIColor(red: 0.48, green: 0.29, blue: 0.14, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            var y: CGFloat = 0, i = 0
            while y < size.height {
                let v = CGFloat((i * 37) % 11) / 100 - 0.05
                UIColor(red: 0.48 + v, green: 0.29 + v * 0.8, blue: 0.14 + v * 0.6, alpha: 1).setFill()
                let band = CGFloat(3 + (i * 7) % 9)
                context.fill(CGRect(x: 0, y: y, width: size.width, height: band))
                y += band; i += 1
            }
        }
        let projection = CIFilter.perspectiveTransform()
        projection.inputImage = CIImage(cgImage: flat.cgImage!)
        // CoreImage 原点在左下
        projection.topLeft = CGPoint(x: 70, y: size.height - 360)
        projection.topRight = CGPoint(x: 1130, y: size.height - 320)
        projection.bottomRight = CGPoint(x: 1160, y: size.height - 1150)
        projection.bottomLeft = CGPoint(x: 40, y: size.height - 1180)
        let extent = CGRect(origin: .zero, size: size)
        let context = CIContext()
        let composed = projection.outputImage!.composited(over: CIImage(cgImage: desk.cgImage!)).cropped(to: extent)
        return context.createCGImage(composed, from: extent)!
    }
}

/// 演示相机：把合成画面当作取景帧，持续送去检测；拍照返回这张图的 JPEG。
@MainActor
final class DemoScanCameraSource: ScanCameraSource {
    var onDetection: ((PageDetection) -> Void)?
    var mode: ScanCaptureMode = .singlePage
    private let image: CGImage
    private var loop: Task<Void, Never>?

    init(image: CGImage? = nil) {
        let path = UserDefaults.standard.string(forKey: "ScanSewDemoImage")
        self.image = image ?? path.flatMap { UIImage(contentsOfFile: $0)?.cgImage } ?? CameraDemo.renderScene()
    }

    var preview: ScanCameraPreviewContent { .still(UIImage(cgImage: image)) }

    func start() async -> ScanCameraStartResult {
        loop?.cancel()
        let image = image
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let mode = self?.mode else { return }
                let detection = await Task.detached(priority: .userInitiated) {
                    BookPageDetector.live.detect(image, mode: mode)
                }.value
                guard !Task.isCancelled else { return }
                self?.onDetection?(detection)
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        return .running
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    func capturePhoto(flash: ScanFlashMode) async throws -> Data {
        guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.9) else { throw ScanError.processingFailed }
        return data
    }
}
#endif
