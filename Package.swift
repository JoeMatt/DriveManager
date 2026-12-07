// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "DriveManager",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Discovery, pairing and the encrypted channel for showing another Mac's drives.
        // Pinned to a commit on master. Move it on purpose, or to a release tag once there is one.
        .package(url: "https://github.com/JoeMatt/drivelink", revision: "f456fffba08a1a6cfbb4758b65586c77fa3b2ecd"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        .executableTarget(name: "DriveManager", dependencies: [
            .product(name: "DriveLink", package: "drivelink"),
            .product(name: "Sparkle", package: "Sparkle")
        ],
                          path: "Sources/DriveManager"),
        .testTarget(name: "DriveManagerTests", dependencies: ["DriveManager"])
    ]
)
