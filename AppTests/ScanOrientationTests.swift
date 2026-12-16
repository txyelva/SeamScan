import ImageIO
import Testing
import UIKit
@testable import ScanSew

struct ScanOrientationTests {
    @Test func allUIImageOrientationsRoundTripThroughEXIF() {
        let pairs: [(UIImage.Orientation, CGImagePropertyOrientation)] = [
            (.up, .up), (.upMirrored, .upMirrored), (.down, .down), (.downMirrored, .downMirrored),
            (.leftMirrored, .leftMirrored), (.right, .right), (.rightMirrored, .rightMirrored), (.left, .left)
        ]
        for (ui, exif) in pairs {
            #expect(ui.exifOrientation == exif)
            #expect(UIImage.Orientation(exifOrientation: exif) == ui)
        }
    }
}
