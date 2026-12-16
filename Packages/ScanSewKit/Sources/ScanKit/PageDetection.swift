import CoreGraphics
import Foundation

/// 扫描相机的两种模式。
public enum ScanCaptureMode: String, CaseIterable, Codable, Sendable, Identifiable {
    /// 单页：一张纸，或摊开的书里的一页（中缝可以当作一条页边）
    case singlePage
    /// 书籍双页：整本摊开的两页 + 中缝
    case bookSpread

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .singlePage: "单页"
        case .bookSpread: "书籍双页"
        }
    }
}

/// 书本中缝（装订线）。坐标与 `DocumentQuad` 相同：归一化 0...1，原点在左下角。
/// `top` 在外框上边，`bottom` 在外框下边。
public struct GutterLine: Equatable, Codable, Sendable {
    public var top: CGPoint
    public var bottom: CGPoint

    public init(top: CGPoint, bottom: CGPoint) {
        self.top = top
        self.bottom = bottom
    }

    /// 中缝在画面中部的横坐标（0...1）
    public var midX: Double { Double(top.x + bottom.x) / 2 }
}

/// 一帧（或一张照片）的页面检测结果。坐标都是归一化、原点左下，与 `DocumentQuad` 一致，
/// 所以下采样检测的结果可以直接用在全分辨率原图上。
public struct PageDetection: Equatable, Codable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// 找到了可信的页面
        case found
        /// 有候选，但把握不大：可以显示供参考，不能自动拍
        case lowConfidence
        /// 没有找到页面
        case notFound
    }

    public var mode: ScanCaptureMode
    /// 单页：这一页的四角。双页：整本摊开两页的外框。
    public var quad: DocumentQuad
    /// 双页：中缝。单页：如果这一页是从摊开的书里拆出来的，记下作为页边的那条中缝（用来决定是否压平）。
    public var gutter: GutterLine?
    /// 外框的可信度 0...1
    public var confidence: Double
    /// 中缝的可信度 0...1（没有中缝时为 0）
    public var gutterConfidence: Double
    public var status: Status

    public init(mode: ScanCaptureMode, quad: DocumentQuad, gutter: GutterLine?, confidence: Double,
                gutterConfidence: Double, status: Status) {
        self.mode = mode
        self.quad = quad
        self.gutter = gutter
        self.confidence = confidence
        self.gutterConfidence = gutterConfidence
        self.status = status
    }

    /// 没有找到页面时的占位结果（整张图，不可自动拍）。
    public static func notFound(_ mode: ScanCaptureMode) -> PageDetection {
        PageDetection(mode: mode, quad: .full, gutter: nil, confidence: 0, gutterConfidence: 0, status: .notFound)
    }

    /// 这一页来自摊开的书（找到了中缝），审片时应当按书页压平。
    public var isBookPage: Bool { gutter != nil && gutterConfidence >= 0.35 }

    /// 双页模式下拆出的左右两页；单页模式或没有中缝时返回 `[quad]`。
    public var pageQuads: [DocumentQuad] {
        guard mode == .bookSpread, let gutter else { return [quad] }
        return quad.split(at: gutter)
    }
}

public extension DocumentQuad {
    /// 按中缝把外框拆成左、右两页。拆出的四边形不合法时（中缝贴边、交叉）退回整个外框。
    func split(at gutter: GutterLine) -> [DocumentQuad] {
        let left = DocumentQuad(topLeft: topLeft, topRight: gutter.top, bottomRight: gutter.bottom, bottomLeft: bottomLeft)
        let right = DocumentQuad(topLeft: gutter.top, topRight: topRight, bottomRight: bottomRight, bottomLeft: gutter.bottom)
        guard left.isValid, right.isValid else { return [self] }
        return [left, right]
    }

    /// 四个角，按左上、右上、右下、左下排列。
    var corners: [CGPoint] { [topLeft, topRight, bottomRight, bottomLeft] }

    init(corners: [CGPoint]) {
        precondition(corners.count == 4)
        self.init(topLeft: corners[0], topRight: corners[1], bottomRight: corners[2], bottomLeft: corners[3])
    }

    /// 归一化面积（整张图为 1）。
    var area: Double {
        let p = corners
        var sum: CGFloat = 0
        for i in 0..<4 {
            let a = p[i], b = p[(i + 1) % 4]
            sum += a.x * b.y - b.x * a.y
        }
        return Double(abs(sum) / 2)
    }

    /// 两个四边形对应角之间的最大距离（归一化坐标，按画面宽高比换算成同一尺度）。
    func maximumCornerDistance(to other: DocumentQuad, aspect: Double = 1) -> Double {
        zip(corners, other.corners).map { a, b in
            hypot(Double(a.x - b.x) * aspect, Double(a.y - b.y))
        }.max() ?? 0
    }
}
