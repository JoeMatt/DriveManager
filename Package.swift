// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "DriveManager",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Discovery, pairing and the encrypted channel for showing another Mac's drives.
        // On the pull request branch until that is merged; then pin a release tag here.
        .package(url: "https://github.com/JoeMatt/drivelink", branch: "claude/project-thread-i083a6")
    ],
    targets: [
        .executableTarget(name: "DriveManager", dependencies: [.product(name: "DriveLink", package: "drivelink")],
                          path: "Sources/DriveManager"),
        .testTarget(name: "DriveManagerTests", dependencies: ["DriveManager"])
    ]
)
