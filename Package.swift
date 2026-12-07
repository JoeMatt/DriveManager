// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "DriveManager",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Discovery, pairing and the encrypted channel for showing another Mac's drives.
        // Pinned to a commit on master. Move it on purpose, or to a release tag once there is one.
        .package(url: "https://github.com/JoeMatt/drivelink", revision: "cb62fbd9da473c93aec3dfe79fa3021ca16d7694")
    ],
    targets: [
        .executableTarget(name: "DriveManager", dependencies: [.product(name: "DriveLink", package: "drivelink")],
                          path: "Sources/DriveManager"),
        .testTarget(name: "DriveManagerTests", dependencies: ["DriveManager"])
    ]
)
