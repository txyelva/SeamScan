import CoreGraphics
import Foundation
import StitchKit

/// 同一时刻只解码一个图块，已离开可见区域的请求在读取源图前退出。
public actor StitchPreviewRenderer {
    private let source: any StitchImageSource
    // 图块任务可能比编辑页多存活片刻，让它持有原图文件的目录。
    private let workspace: StitchWorkspace?
    private var cachedIndex: Int?
    private var cachedImage: CGImage?
    private var cachedSeamImages: SeamImages?

    public init(source: any StitchImageSource, workspace: StitchWorkspace?) {
        self.source = source
        self.workspace = workspace
    }

    public func seamImages(_ index: Int, pixelWidth: Int) throws -> SeamImages {
        try Task.checkCancellation()
        cachedSeamImages = nil
        var entries: [Int: SeamImages.Entry] = [:]
        for sourceIndex in index...(index + 1) {
            try Task.checkCancellation()
            let original = try source.image(at: sourceIndex)
            let width = min(original.width, max(1, pixelWidth))
            let height = max(1, Int((Double(original.height) * Double(width) / Double(original.width)).rounded()))
            let image = width == original.width ? original : try ImageScaling.resize(original, to: CGSize(width: width, height: height))
            entries[sourceIndex] = SeamImages.Entry(image: image, sourceWidth: original.width, sourceHeight: original.height)
        }
        try Task.checkCancellation()
        let images = SeamImages(index: index, entries: entries)
        cachedSeamImages = images
        return images
    }

    public func seamBands(_ bands: SeamPreviewBands, plan: StitchPlan, pixelWidth: Int,
                   statusBar: StitchStatusBar?) throws -> SeamPreviewImages {
        defer { cachedSeamImages = nil }
        if statusBar == nil {
            _ = try seamImages(bands.index, pixelWidth: Int(plan.canvasSize.width))
        }
        func renderBand(_ rows: Range<Int>) throws -> CGImage {
            let tile = StitchPreviewTile(id: rows.lowerBound, plan: StitchPlanRegion.rows(rows, of: plan), pixelWidth: pixelWidth)
            return try render(tile, redactions: [], statusBar: statusBar, plan: plan)
        }
        return try SeamPreviewImages(upper: renderBand(bands.upper), lower: renderBand(bands.lower))
    }

    public func render(_ tile: StitchPreviewTile) throws -> CGImage {
        try Task.checkCancellation()
        return try StitchCanvasRegion.render(tile.plan, width: tile.pixelWidth) { index in
            // 复用实时预览已解码的完整原图，让松手后的图块尽快跟上。
            if let entry = cachedSeamImages?.entries[index], entry.image.width == entry.sourceWidth { return entry.image }
            if index == cachedIndex, let cachedImage { return cachedImage }
            cachedImage = nil
            let image = try source.image(at: index)
            cachedIndex = index
            cachedImage = image
            return image
        }
    }

    public func render(
        _ tile: StitchPreviewTile, redactions: [StitchRedaction], statusBar: StitchStatusBar?, plan: StitchPlan
    ) throws -> CGImage {
        guard !redactions.isEmpty || statusBar != nil else { return try render(tile) }
        let source = StitchRedactedSource(plan: plan, source: source, redactions: redactions, statusBar: statusBar)
        let image = try source.image(rows: tile.id..<(tile.id + Int(tile.plan.canvasSize.height)))
        guard tile.pixelWidth < image.width else { return image }
        let height = max(1, Int((Double(image.height) * Double(tile.pixelWidth) / Double(image.width)).rounded()))
        return try ImageScaling.resize(image, to: CGSize(width: tile.pixelWidth, height: height))
    }
}

public nonisolated struct SeamPreviewBands: Equatable, Sendable {
    public let index: Int
    public let upper: Range<Int>
    public let lower: Range<Int>

    public init(sourcePlan: StitchPlan, index: Int, viewportRows: Int) {
        self.index = index
        let seamY = sourcePlan.seams[index].canvasY
        let height = Int(sourcePlan.canvasSize.height)
        func rowsInSource(_ index: Int) -> Int {
            sourcePlan.segments.lazy.filter { $0.sourceIndex == index }.reduce(0) { $0 + Int($1.sourceRect.height) }
        }
        // 最多保留正在编辑的两张图，加上两侧各半个视口的已拼内容。
        upper = max(0, seamY - rowsInSource(index) - viewportRows)..<seamY
        lower = seamY..<min(height, seamY + rowsInSource(index + 1) + viewportRows)
    }
}

public nonisolated struct SeamPreviewImages: Sendable {
    public let upper: CGImage
    public let lower: CGImage
}

public nonisolated struct SeamImages: Sendable {
    public struct Entry: Sendable {
        public let image: CGImage
        public let sourceWidth: Int
        public let sourceHeight: Int
    }

    public let index: Int
    public let entries: [Int: Entry]
}

public nonisolated struct StitchPreviewTile: Equatable, Sendable, Identifiable {
    public static let tileHeight = 768

    public let id: Int
    public let plan: StitchPlan
    public let pixelWidth: Int

    public init(id: Int, plan: StitchPlan, pixelWidth: Int) {
        self.id = id
        self.plan = plan
        self.pixelWidth = pixelWidth
    }

    public static func targetPixelWidth(viewWidth: CGFloat, displayScale: CGFloat, imageWidth: Int) -> Int {
        min(imageWidth, max(1, Int((viewWidth * displayScale).rounded(.up))))
    }

    public static func make(from plan: StitchPlan, pixelWidth: Int) -> [Self] {
        let canvasHeight = Int(plan.canvasSize.height)
        return stride(from: 0, to: canvasHeight, by: tileHeight).map { top in
            make(from: plan, top: top, pixelWidth: pixelWidth)
        }
    }

    public static func make(from plan: StitchPlan, top: Int, pixelWidth: Int) -> Self {
        let end = min(top + tileHeight, Int(plan.canvasSize.height))
        return Self(id: top, plan: StitchCanvasRegion.plan(plan, rows: top..<end), pixelWidth: pixelWidth)
    }
}
