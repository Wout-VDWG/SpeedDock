// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SpeedDock",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "SpeedDock",
            path: "Sources/SpeedDock"
        )
    ]
)
