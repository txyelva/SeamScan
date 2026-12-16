import ScanSewAppCore
import LibraryKit
import Foundation
import Observation
import ScanKit
import SharedKit
import StitchKit

/// 依赖注入容器：所有服务在这里创建一次，通过 SwiftUI Environment 传给页面。
/// 测试或预览时可以把任意一项换成假实现。
@Observable
final class AppEnvironment {
    let library: LibraryStore
    let photos: PhotoLibraryService
    let inbox: InboxService
    let router: AppRouter

    let stitchPipeline: StitchPipeline
    let enhancer: any ImageEnhancing
    let ocr: ScanOCR
    let exporter: any DocumentExporting
    let aiProviders: AIProviderStore

    init(
        library: LibraryStore,
        photos: PhotoLibraryService = PhotoLibraryService(),
        inbox: InboxService = InboxService(),
        router: AppRouter = AppRouter(),
        stitchPipeline: StitchPipeline = StitchPipeline(),
        enhancer: any ImageEnhancing = CoreImageEnhancer(),
        textRecognizer: any TextRecognizing = VisionTextRecognizer(classicMaximumDimension: 3_200),
        exporter: any DocumentExporting = PDFKitExporter(),
        aiProviders: AIProviderStore = AIProviderStore()
    ) {
        self.library = library
        self.photos = photos
        self.inbox = inbox
        self.router = router
        self.stitchPipeline = stitchPipeline
        self.enhancer = enhancer
        self.ocr = ScanOCR(library: library, recognizer: textRecognizer, background: IOSBackgroundActivity())
        self.exporter = exporter
        self.aiProviders = aiProviders
    }

    static func live() -> AppEnvironment {
        do {
            return AppEnvironment(library: try LibraryStore())
        } catch {
            // 数据库打不开时退回内存库，至少能用扫描和长图功能；错误写日志便于排查。
            Log.library.fault("LibraryStore 初始化失败：\(error.localizedDescription)")
            return preview()
        }
    }

    static func preview() -> AppEnvironment {
        // swiftlint:disable:next force_try
        AppEnvironment(library: try! LibraryStore(inMemory: true))
    }
}

/// 底部标签页。声明顺序就是标签栏从左到右的顺序：长图是最高频入口，排第一并作为启动首屏。
enum AppTab: Hashable, CaseIterable {
    case stitch, scan, library, settings

    var title: String {
        switch self {
        case .stitch: "长图"
        case .scan: "扫描"
        case .library: "文库"
        case .settings: "设置"
        }
    }

    var systemImage: String {
        switch self {
        case .stitch: "rectangle.stack"
        case .scan: "doc.viewfinder"
        case .library: "book"
        case .settings: "gearshape"
        }
    }
}

/// 长图首屏的待编辑任务：最新一条置顶，其余按时间倒序列在下方。`jobs` 需已按创建时间倒序（`InboxStore.pending()` 的顺序）。
enum PendingStitchJobs {
    static func split<Job>(_ jobs: [Job]) -> (pinned: Job?, others: [Job]) {
        (jobs.first, Array(jobs.dropFirst()))
    }
}

/// 页面跳转与外部入口（URL Scheme、分享扩展、直播扩展完成通知）。
@Observable
final class AppRouter {
    var selectedTab: AppTab = .stitch
    /// 待打开的长图任务（来自分享扩展或直播扩展写入 Inbox 的 jobID）
    var pendingStitchJobID: String?

    var pendingScreenshots: [String]?
    var pendingCamera: UUID?

    func openScreenCaptures(_ identifiers: [String]) {
        guard identifiers.count >= 2 else { return }
        pendingScreenshots = identifiers
        selectedTab = .stitch
    }

    func openCamera() {
        pendingCamera = UUID()
        selectedTab = .scan
    }

    /// URL 约定：
    /// - seamscan://scan                 打开扫描
    /// - seamscan://stitch               打开长图
    /// - seamscan://stitch?job=<jobID>   打开 Inbox 里的长图任务（M3-2 / M5-1）
    func handle(_ url: URL) {
        guard url.scheme == AppLinks.scheme else { return }
        switch url.host() {
        case "scan":
            selectedTab = .scan
        case "stitch":
            selectedTab = .stitch
            pendingStitchJobID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "job" }?.value
        default:
            break
        }
    }
}
