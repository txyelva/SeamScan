import ScanKit
import SharedKit

/// UserDefaults 键集中定义，页面里用 `@AppStorage(AppSettings.Key.xxx)`。
public enum AppSettings {
    public enum Key {
        public static let stitchExportFormat = "stitch.exportFormat"
        public static let deleteOriginalsAfterStitch = "stitch.deleteOriginals"
        public static let detectFixedRegions = "stitch.detectFixedRegions"
        public static let lastHandledScreenshot = "stitch.lastHandledScreenshot"
        public static let lastHandledScreenshotGroup = "stitch.lastHandledScreenshotGroup"
        public static let sliceHeight = "stitch.sliceHeight"
        public static let scanDefaultFilter = "scan.defaultFilter"
        public static let ocrIncludeEnglish = "scan.ocrIncludeEnglish"
    }

    public enum Default {
        public static let stitchExportFormat = ImageFormat.png
        public static let deleteOriginalsAfterStitch = false
        public static let detectFixedRegions = true
        public static let sliceHeight = 4000
        public static let scanDefaultFilter = ScanFilter.enhanced
        public static let ocrIncludeEnglish = true
    }
}
