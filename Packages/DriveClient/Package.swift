// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DriveClient",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "DriveClient", targets: ["DriveClient"]),
    ],
    targets: [
        .target(
            name: "DriveClient",
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "DriveClientTests",
            dependencies: ["DriveClient"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
