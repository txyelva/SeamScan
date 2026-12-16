// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SimAcceptance",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../../Packages/ScanSewKit")],
    targets: [
        .target(name: "AcceptanceModel"),
        .testTarget(name: "AcceptanceModelTests", dependencies: ["AcceptanceModel"]),
        .executableTarget(name: "SimAcceptance", dependencies: [
            "AcceptanceModel",
            .product(name: "StitchKit", package: "ScanSewKit"),
            .product(name: "SharedKit", package: "ScanSewKit"),
        ]),
    ]
)
