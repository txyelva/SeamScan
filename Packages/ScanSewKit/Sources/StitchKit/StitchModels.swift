import CoreGraphics
import Foundation

// MARK: - 坐标约定（所有 StitchKit 代码都遵守）
//
// - 单位一律是源图的像素，不是 point。
// - y 轴向下：第 0 行是图片最上面一行，和 `CGImage.cropping(to:)` 一致。
//   （CGContext 绘制时是 y 轴向上，换算只在 Renderer 里做。）
// - 一张截图从上到下分成三段：固定顶栏 [0, top) · 可滚动区域 [top, height - bottom) · 固定底栏 [height - bottom, height)。
// - 相邻两张 i、i+1 的「偏移量」offset：i+1 的可滚动区域第 r 行（从可滚动区域顶部算起）
//   与 i 的可滚动区域第 r + offset 行内容相同。offset 越大，重叠越少；offset == 可滚动区域高度表示完全没有重叠。

/// 拼接方向。M1 只实现竖向；横向留给以后（拼宽屏或横向滚动的内容）。
public enum StitchDirection: String, Codable, Sendable {
    case vertical
    case horizontal
}

/// 每张截图都相同的固定区域高度（像素），例如状态栏、导航栏、输入框、标签栏。
public struct FixedRegions: Equatable, Codable, Sendable {
    public var top: Int
    public var bottom: Int

    public init(top: Int = 0, bottom: Int = 0) {
        self.top = top
        self.bottom = bottom
    }

    public static let none = FixedRegions()
}

/// 相邻两张图的重叠检测结果。
public struct OverlapResult: Equatable, Codable, Sendable {
    /// 见文件顶部的坐标约定。
    public var offset: Int
    /// 0...1。低于 `StitchOptions.lowConfidenceThreshold` 的拼缝在编辑页高亮提示用户检查。
    public var confidence: Double

    public init(offset: Int, confidence: Double) {
        self.offset = offset
        self.confidence = confidence
    }
}

/// 用户在编辑页对某条拼缝的手动修改。
public struct SeamOverride: Equatable, Codable, Sendable {
    /// 手动修正的对齐偏移量；nil 表示沿用自动检测结果。
    public var offset: Int?
    /// 在重叠区域内的切换位置，0 = 重叠区顶部，1 = 底部；nil 表示默认值 0.5。
    /// 用于避开切到一行文字、一个头像的情况。
    public var cutPosition: Double?

    public init(offset: Int? = nil, cutPosition: Double? = nil) {
        self.offset = offset
        self.cutPosition = cutPosition
    }
}

public struct StitchOptions: Equatable, Codable, Sendable {
    public var direction: StitchDirection = .vertical
    /// 是否自动检测固定顶栏/底栏。关闭后视为 `FixedRegions.none`，除非 `manualFixedRegions` 有值。
    public var detectFixedRegions: Bool = true
    /// 用户手动指定的固定区域，优先于自动检测。
    public var manualFixedRegions: FixedRegions?
    /// 重叠少于这么多像素时认为不可信。
    public var minimumOverlap: Int = 40
    /// 检测时把图片缩小到这个宽度再比较（速度 vs 精度的取舍）；结果需要换算回原图像素。
    public var analysisWidth: Int = 360
    public var lowConfidenceThreshold: Double = 0.6
    /// 输出图片的像素上限（宽 × 高）。超过时 `StitchPipeline` 抛出 `.outputTooLarge`，界面提示切片导出。
    public var maximumOutputPixels: Int = 200_000_000
    /// 识别压在内容上、每张截图位置不变但会透出内容的条（iOS 26 悬浮标签栏、悬浮按钮、底部广告条、滚动边缘模糊），
    /// 并入固定区域，拼缝避开它们（M1-overlay-bar）。只在自动检测固定区域时生效。
    public var detectOverlayBands: Bool = true
    /// 识别左右两侧位置固定的竖向侧栏（iPhone Duo 外屏的竖排导航、iPad 分栏的侧边栏），
    /// 重叠检测只比较中间滚动的内容列（Duo 侧栏）。普通竖屏截图检测结果为没有侧栏，行为不变。
    public var detectSideRails: Bool = true
    /// 检测到侧栏时，长图里侧栏怎么处理。没有侧栏时不起作用。
    public var sideRailMode: SideRailMode = .singleChrome

    public init() {}

    enum CodingKeys: String, CodingKey {
        case direction, detectFixedRegions, manualFixedRegions, minimumOverlap, analysisWidth,
             lowConfidenceThreshold, maximumOutputPixels, detectOverlayBands, detectSideRails, sideRailMode
    }

    /// 与自动合成的解码相同（原有字段缺少时照样报错），只是 M1-overlay-bar 之前编码的 JSON 没有
    /// `detectOverlayBands`，缺少时取默认值 true。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        direction = try container.decode(StitchDirection.self, forKey: .direction)
        detectFixedRegions = try container.decode(Bool.self, forKey: .detectFixedRegions)
        manualFixedRegions = try container.decodeIfPresent(FixedRegions.self, forKey: .manualFixedRegions)
        minimumOverlap = try container.decode(Int.self, forKey: .minimumOverlap)
        analysisWidth = try container.decode(Int.self, forKey: .analysisWidth)
        lowConfidenceThreshold = try container.decode(Double.self, forKey: .lowConfidenceThreshold)
        maximumOutputPixels = try container.decode(Int.self, forKey: .maximumOutputPixels)
        detectOverlayBands = try container.decodeIfPresent(Bool.self, forKey: .detectOverlayBands) ?? true
        detectSideRails = try container.decodeIfPresent(Bool.self, forKey: .detectSideRails) ?? true
        sideRailMode = try container.decodeIfPresent(SideRailMode.self, forKey: .sideRailMode) ?? .singleChrome
    }
}

// MARK: - 固定侧栏（Duo 侧栏）

/// 长图里固定侧栏的处理方式。
public enum SideRailMode: String, Codable, Sendable, CaseIterable {
    /// 单份侧栏：保持原宽度；侧栏上段取第一张、下段取最后一张，中间用侧栏空隙处的底色贯通
    case singleChrome
    /// 裁去侧栏：只保留中间滚动的内容列
    case cropRail
    /// 原样：整幅截图原样拼接，侧栏随每段重复
    case keepOriginal
}

/// 一侧的固定竖向侧栏（单位：原图像素）。
public struct SideRail: Equatable, Codable, Sendable {
    /// 侧栏宽度（从图片左边或右边算起）
    public var width: Int
    /// 「单份侧栏」上下两段的分界行：上段 [0, splitY) 取第一张，下段 [splitY, 高) 取最后一张，
    /// 中间用最后一张的第 `fillRow` 行逐行重复填满。
    /// 0 表示整条侧栏取最后一张，屏高表示整条侧栏取第一张。
    public var splitY: Int
    /// 中间贯通段重复的源行（最后一张）。当空隙在侧栏中部时，取分界行以衔接两段底色。
    public var fillRow: Int

    /// 最外侧需要去掉滚动条的列数。旧分析没有此字段。
    var edgeInset: Int?

    public init(width: Int, splitY: Int, fillRow: Int) {
        self.width = width
        self.splitY = splitY
        self.fillRow = fillRow
    }

    init(width: Int, splitY: Int, fillRow: Int, edgeInset: Int) {
        self.init(width: width, splitY: splitY, fillRow: fillRow)
        self.edgeInset = edgeInset > 0 ? edgeInset : nil
    }
}

/// 截图左右两侧位置固定的侧栏。普通竖屏截图两侧都是 nil。
public struct FixedSideRails: Equatable, Codable, Sendable {
    public var left: SideRail?
    public var right: SideRail?

    public init(left: SideRail? = nil, right: SideRail? = nil) {
        self.left = left
        self.right = right
    }

    public static let none = FixedSideRails()

    public var isEmpty: Bool { left == nil && right == nil }
    public var leftWidth: Int { left?.width ?? 0 }
    public var rightWidth: Int { right?.width ?? 0 }

    /// 中间滚动的内容列 `left ..< (width - right)`。
    public func contentColumns(width: Int) -> Range<Int> {
        let start = min(max(0, leftWidth), width)
        return start..<max(start, width - max(0, rightWidth))
    }
}

/// 「单份侧栏」模式下贴在侧栏列上的一块（在拼接段之后绘制，盖住段里重复的侧栏）。
public struct RailPatch: Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// 原样复制 `sourceRect`，目标高度等于源高度
        case copy
        /// `sourceRect` 只有一行，在目标区域内逐行重复（中间贯通段）
        case repeatRow
    }

    public var kind: Kind
    public var sourceIndex: Int
    public var sourceRect: CGRect
    public var destinationX: Int
    public var destinationY: Int
    /// 目标区域高度（像素）
    public var height: Int

    public init(kind: Kind, sourceIndex: Int, sourceRect: CGRect, destinationX: Int, destinationY: Int, height: Int) {
        self.kind = kind
        self.sourceIndex = sourceIndex
        self.sourceRect = sourceRect
        self.destinationX = destinationX
        self.destinationY = destinationY
        self.height = height
    }

    /// 只保留画布 `rows` 内的部分，目标坐标改为相对 `rows.lowerBound`。不相交时返回 nil。
    public func clipped(to rows: Range<Int>) -> RailPatch? {
        let start = max(rows.lowerBound, destinationY)
        let end = min(rows.upperBound, destinationY + height)
        guard start < end else { return nil }
        var patch = self
        if kind == .copy {
            patch.sourceRect.origin.y += CGFloat(start - destinationY)
            patch.sourceRect.size.height = CGFloat(end - start)
        }
        patch.destinationY = start - rows.lowerBound
        patch.height = end - start
        return patch
    }
}

/// 长图里的一段：从第 `sourceIndex` 张图裁出 `sourceRect`，贴到画布的 `destinationY` 处。
public struct StitchSegment: Equatable, Codable, Sendable {
    public var sourceIndex: Int
    public var sourceRect: CGRect
    public var destinationY: Int

    public init(sourceIndex: Int, sourceRect: CGRect, destinationY: Int) {
        self.sourceIndex = sourceIndex
        self.sourceRect = sourceRect
        self.destinationY = destinationY
    }
}

/// 一条拼缝在最终画布中的位置，用于编辑页显示标记和拖动手柄。
public struct SeamMarker: Equatable, Codable, Sendable {
    /// 拼缝位于第 `index` 张和第 `index + 1` 张之间。
    public var index: Int
    public var canvasY: Int
    public var overlap: OverlapResult
    public var isLowConfidence: Bool
}

/// 拼接方案：纯数据，渲染前可以反复调整，也可以持久化以便以后继续编辑。
public struct StitchPlan: Equatable, Codable, Sendable {
    /// Applied before interpreting source rectangles. Empty for native equal-width inputs.
    public internal(set) var inputGeometry: [StitchInputGeometry] = []
    public var canvasSize: CGSize
    public var fixedRegions: FixedRegions
    public var segments: [StitchSegment]
    public var seams: [SeamMarker]
    /// 「单份侧栏」模式的侧栏贴片，画完 `segments` 后按顺序绘制。其他模式和没有侧栏时为空。
    public var railPatches: [RailPatch] = []

    public init(canvasSize: CGSize, fixedRegions: FixedRegions, segments: [StitchSegment], seams: [SeamMarker]) {
        self.canvasSize = canvasSize
        self.fixedRegions = fixedRegions
        self.segments = segments
        self.seams = seams
    }

    public init(canvasSize: CGSize, fixedRegions: FixedRegions, segments: [StitchSegment], seams: [SeamMarker],
                railPatches: [RailPatch]) {
        self.init(canvasSize: canvasSize, fixedRegions: fixedRegions, segments: segments, seams: seams)
        self.railPatches = railPatches
    }

    enum CodingKeys: String, CodingKey {
        case canvasSize, fixedRegions, segments, seams, railPatches, inputGeometry
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        canvasSize = try container.decode(CGSize.self, forKey: .canvasSize)
        fixedRegions = try container.decode(FixedRegions.self, forKey: .fixedRegions)
        segments = try container.decode([StitchSegment].self, forKey: .segments)
        seams = try container.decode([SeamMarker].self, forKey: .seams)
        inputGeometry = try container.decodeIfPresent([StitchInputGeometry].self, forKey: .inputGeometry) ?? []
        railPatches = try container.decodeIfPresent([RailPatch].self, forKey: .railPatches) ?? []
    }
}

public enum StitchError: Error, Equatable, Sendable {
    case notEnoughImages
    case mismatchedWidths
    case invalidFixedRegions
    case outputTooLarge(pixels: Int)
    case renderFailed
    case cancelled
    /// 尚未实现的功能。框架阶段的占位实现会抛出它，填充功能后应当不再出现。
    case notImplemented(String)
}
