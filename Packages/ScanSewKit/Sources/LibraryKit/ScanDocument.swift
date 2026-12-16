import Foundation
import SwiftData

/// 文库里的一份扫描文档。页面图片存在 App Group 文件夹里，数据库只存相对路径和文字。
@Model
public final class ScanDocument {
    @Attribute(.unique) public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    @Relationship(deleteRule: .cascade, inverse: \ScanPage.document)
    public var pages: [ScanPage]

    public init(id: UUID = UUID(), title: String, createdAt: Date = .now) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.pages = []
    }

    /// 按页码排序后的页面（SwiftData 的关系数组本身不保证顺序）。
    public var orderedPages: [ScanPage] { pages.sorted { $0.order < $1.order } }

    /// 全文，用于搜索和「复制全部文字」。
    public var fullText: String { orderedPages.compactMap(\.recognizedText).joined(separator: "\n\n") }

    /// 默认标题：「扫描 2026-12-07 14:30」。M5 会改成按内容自动命名。
    public static func defaultTitle(for date: Date = .now) -> String {
        "扫描 " + date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
    }
}

@Model
public final class ScanPage {
    @Attribute(.unique) public var id: UUID
    public var order: Int
    /// 相对 `AppGroup.Directory.scans` 的路径
    public var originalImagePath: String
    /// 应用滤镜后的图片；nil 表示尚未生成，显示原图
    public var processedImagePath: String?
    /// `ScanFilter.rawValue`。LibraryKit 不依赖 ScanKit，所以这里存字符串。
    public var filterRawValue: String
    public var recognizedText: String?
    /// 保存 OCR 行和坐标，供可搜索 PDF 使用。旧文档可为空。
    public var recognizedTextLayout: Data?
    public var document: ScanDocument?

    public init(id: UUID = UUID(), order: Int, originalImagePath: String, filterRawValue: String = "enhanced") {
        self.id = id
        self.order = order
        self.originalImagePath = originalImagePath
        self.filterRawValue = filterRawValue
    }
}
