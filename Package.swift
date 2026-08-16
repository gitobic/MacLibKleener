// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacLibKleener",
    // Kept low so a universal binary built here also runs on older Macs.
    platforms: [.macOS(.v11)],
    targets: [
        .executableTarget(
            name: "maclibkleener",
            path: "Sources/maclibkleener",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
