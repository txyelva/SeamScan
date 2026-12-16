import Foundation

public enum RecentScreenshotBatch {
    /// A rolling ten-minute window, in capture order. A single image is never a batch.
    public static func indices(dates: [Date], now: Date) -> [Int] {
        let cutoff = now.addingTimeInterval(-600)
        let recent = dates.indices.filter { dates[$0] >= cutoff && dates[$0] <= now }
            .sorted { (dates[$0], $0) < (dates[$1], $1) }
        return recent.count >= 2 ? recent : []
    }
}
