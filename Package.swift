// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "DriveManager",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "DriveManager", path: "Sources/DriveManager"),
        .testTarget(name: "DriveManagerTests", dependencies: ["DriveManager"])
    ]
)
