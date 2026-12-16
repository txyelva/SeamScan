import CoreGraphics
import Foundation
import SharedKit

public nonisolated enum PDFPageRasterizer {
    public static func render(_ page: CGPDFPage, to url: URL) throws {
        let bounds = page.getBoxRect(.cropBox)
        let longest = max(bounds.width, bounds.height)
        guard bounds.width > 0, bounds.height > 0, longest.isFinite else { throw LocalDocumentImport.Issue.unreadable }
        let scale = min(2.5, 3000 / longest)
        let rotated = abs(page.rotationAngle) % 180 == 90
        let width = max(1, Int(((rotated ? bounds.height : bounds.width) * scale).rounded()))
        let height = max(1, Int(((rotated ? bounds.width : bounds.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw LocalDocumentImport.Issue.unreadable }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw LocalDocumentImport.Issue.unreadable }
        try ImageFile.write(image, to: url, format: .png)
    }
}
