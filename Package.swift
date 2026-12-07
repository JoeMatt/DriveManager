// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "DriveManager",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Discovery, pairing and the encrypted channel for showing another Mac's drives.
        // Any 0.1.x release. A DriveLink change that breaks the API comes out as a new minor
        // version, so move this line on purpose when that happens.
        .package(url: "https://github.com/JoeMatt/drivelink", .upToNextMinor(from: "0.1.0")),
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
