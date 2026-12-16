#if DEBUG
import Foundation

public enum AIRestoreDiagnostics {
    public nonisolated static var root: URL? {
        guard let theme = ProcessInfo.processInfo.environment["SCANSEW_AI_ACCEPTANCE"], ["light", "dark"].contains(theme) else {
            return nil
        }
        return URL.temporaryDirectory.appending(path: "ScanSew-AI-Acceptance-\(theme)")
    }

    nonisolated static func recordPDF(_ source: URL, isAI: Bool, duration: Duration) {
        guard let root, let data = try? Data(contentsOf: source) else { return }
        let components = duration.components
        let milliseconds = Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
        func write(_ name: String) {
            try? data.write(to: root.appending(path: name + ".pdf"), options: .atomic)
            try? String(format: "%.2f\n", milliseconds).write(
                to: root.appending(path: name + "-render-ms.txt"), atomically: true, encoding: .utf8
            )
        }
        write(isAI ? "restored-latest" : "offline")
        if isAI, !FileManager.default.fileExists(atPath: root.appending(path: "restored-initial.pdf").path) {
            write("restored-initial")
        }
    }
}
#endif
