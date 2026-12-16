import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// 在普通照片里找到文档四个角，并做透视校正（任务卡 M2-5：从相册导入）。
/// 用相机扫描时，VisionKit 的扫描相机已经做好了这一步，不经过这里。
public protocol DocumentDetecting: Sendable {
    /// 返回四个角（归一化坐标，原点左下）；找不到时返回 nil。
    func detectQuad(in image: CGImage) async throws -> DocumentQuad?
    func perspectiveCorrect(_ image: CGImage, quad: DocumentQuad) throws -> CGImage
}

public struct DocumentQuad: Equatable, Codable, Sendable {
    public var topLeft: CGPoint
    public var topRight: CGPoint
    public var bottomRight: CGPoint
    public var bottomLeft: CGPoint

    public init(topLeft: CGPoint, topRight: CGPoint, bottomRight: CGPoint, bottomLeft: CGPoint) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    /// 按顺时针排列的凸四边形。排除重合、交叉以及细到无法校正的边。
    public var isValid: Bool {
        let corners = [topLeft, topRight, bottomRight, bottomLeft]
        guard corners.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return false }
        return corners.indices.allSatisfy { index in
            let a = corners[index]
            let b = corners[(index + 1) % corners.count]
            let c = corners[(index + 2) % corners.count]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            return cross < -0.0001
        }
    }

    /// 整张图（不裁剪）。
    public static let full = DocumentQuad(
        topLeft: CGPoint(x: 0, y: 1), topRight: CGPoint(x: 1, y: 1),
        bottomRight: CGPoint(x: 1, y: 0), bottomLeft: CGPoint(x: 0, y: 0)
    )
}

public struct VisionDocumentDetector: DocumentDetecting {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    public init() {}

    public func detectQuad(in image: CGImage) async throws -> DocumentQuad? {
        if let observation = try? await DetectDocumentSegmentationRequest().perform(on: image) {
            let quad = Self.quad(from: observation)
            if Self.suggestedPageArea(quad) != nil { return quad }
        }
        try Task.checkCancellation()
        // 页面文字较少时，分割可能没有结果。用清晰的纸张轮廓补一个可微调的建议。
        return try await detectRectangularPage(in: image)
    }

    func detectRectangularPage(in image: CGImage) async throws -> DocumentQuad? {
        var request = DetectRectanglesRequest()
        request.minimumConfidence = 0.75
        request.minimumAspectRatio = 0.42
        request.minimumSize = 0.5
        request.maximumObservations = 4
        let candidates = try await request.perform(on: image)
        return candidates.compactMap { observation -> (quad: DocumentQuad, area: Double)? in
            let quad = Self.quad(from: observation)
            return Self.suggestedPageArea(quad).map { (quad, $0) }
        }.max(by: { $0.area < $1.area })?.quad
    }

    /// Both requests may find a text block inside a page. Suggest a crop only for an outline large enough for the paper.
    static func suggestedPageArea(_ quad: DocumentQuad) -> Double? {
        guard quad.isValid else { return nil }
        let points = [quad.topLeft, quad.topRight, quad.bottomRight, quad.bottomLeft]
        let area = abs(zip(points, points.dropFirst() + [points[0]]).reduce(0) {
            $0 + $1.0.x * $1.1.y - $1.0.y * $1.1.x
        } / 2)
        return area >= 0.42 ? Double(area) : nil
    }

    private static func quad(from observation: any QuadrilateralProviding) -> DocumentQuad {
        DocumentQuad(
            topLeft: observation.topLeft.cgPoint, topRight: observation.topRight.cgPoint,
            bottomRight: observation.bottomRight.cgPoint, bottomLeft: observation.bottomLeft.cgPoint
        )
    }

    public func perspectiveCorrect(_ image: CGImage, quad: DocumentQuad) throws -> CGImage {
        guard quad.isValid else { throw ScanError.noDocumentFound }
        if quad == .full { return image }

        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = CIImage(cgImage: image)
        filter.crop = true
        func pixels(_ corner: CGPoint) -> CGPoint {
            CGPoint(x: corner.x * CGFloat(image.width), y: corner.y * CGFloat(image.height))
        }
        filter.topLeft = pixels(quad.topLeft)
        filter.topRight = pixels(quad.topRight)
        filter.bottomRight = pixels(quad.bottomRight)
        filter.bottomLeft = pixels(quad.bottomLeft)

        let maximumSide = CGFloat(max(image.width, image.height)) * 2
        guard let output = filter.outputImage,
              !output.extent.isEmpty, output.extent.width <= maximumSide, output.extent.height <= maximumSide,
              let corrected = Self.context.createCGImage(output, from: output.extent) else {
            throw ScanError.processingFailed
        }
        return corrected
    }
}
