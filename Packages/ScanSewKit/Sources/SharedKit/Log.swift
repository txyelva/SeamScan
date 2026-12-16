import OSLog

/// 统一日志入口：`Log.stitch.debug("...")`。在「控制台」App 里按 subsystem 过滤即可看到扩展里的日志。
public enum Log {
    public static let subsystem = "ScanSew"
    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let stitch = Logger(subsystem: subsystem, category: "stitch")
    public static let scan = Logger(subsystem: subsystem, category: "scan")
    public static let library = Logger(subsystem: subsystem, category: "library")
    public static let broadcast = Logger(subsystem: subsystem, category: "broadcast")
}
