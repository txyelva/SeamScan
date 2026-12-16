// swift-tools-version: 6.2
// ScanSewKit：与界面无关的核心能力。可以在 macOS 上直接 `swift test`，不需要模拟器。
//
// 依赖方向（只能自上而下）：
//   LibraryKit ─┐
//   ScanKit   ──┼─► SharedKit
//   StitchKit ──┘
// StitchKit 会被直播扩展链接（内存只有约 50 MB），不得依赖 UIKit、SwiftData 或其他重量级模块。
import PackageDescription

let package = Package(
    name: "ScanSewKit",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ScanSewAppCore", targets: ["ScanSewAppCore"]),
        .executable(name: "AIRestoreEval", targets: ["AIRestoreEval"]),
        .library(name: "SharedKit", targets: ["SharedKit"]),
        .library(name: "StitchKit", targets: ["StitchKit"]),
        .library(name: "ScanKit", targets: ["ScanKit"]),
        .library(name: "LibraryKit", targets: ["LibraryKit"]),
        .library(name: "MarkupKit", targets: ["MarkupKit"]),
        .library(name: "CaptureKit", targets: ["CaptureKit"]),
    ],
    targets: [
        .target(name: "ScanSewAppCore",
                dependencies: ["SharedKit", "StitchKit", "ScanKit", "LibraryKit", "MarkupKit"],
                swiftSettings: [.defaultIsolation(MainActor.self)]),
        .target(name: "SharedKit"),
        .target(name: "StitchKit", dependencies: ["SharedKit"]),
        // 扫描相机每秒要跑十几次页面检测：调试版也开优化，否则 Xcode 真机调试时检测只有不到 1 帧每秒
        .target(name: "ScanKit", dependencies: ["SharedKit"],
                resources: [.process("Resources")],
                swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .target(name: "LibraryKit", dependencies: ["SharedKit"]),
        .target(name: "MarkupKit", dependencies: ["SharedKit", "StitchKit"]),
        .target(name: "CaptureKit", dependencies: ["SharedKit", "StitchKit", "ScanKit"]),
        .executableTarget(name: "AIRestoreEval",
                          dependencies: ["ScanSewAppCore", "ScanKit", "LibraryKit"],
                          path: "Eval/AIRestore",
                          resources: [.copy("Fixtures")]),
        .testTarget(name: "ScanSewAppCoreTests",
                    dependencies: ["ScanSewAppCore", "SharedKit", "StitchKit", "LibraryKit", "ScanKit"],
                    resources: [.copy("Fixtures")]),
        .testTarget(name: "MarkupKitTests", dependencies: ["MarkupKit"]),
        .testTarget(name: "CaptureKitTests", dependencies: ["CaptureKit"]),
        .testTarget(name: "SharedKitTests", dependencies: ["SharedKit"]),
        .testTarget(name: "StitchKitTests", dependencies: ["StitchKit"]),
        .testTarget(name: "ScanKitTests", dependencies: ["ScanKit"]),
        .testTarget(name: "LibraryKitTests", dependencies: ["LibraryKit"]),
    ],
    swiftLanguageModes: [.v6]
)
