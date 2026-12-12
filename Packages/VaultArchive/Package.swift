// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VaultArchive",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "VaultArchive", targets: ["VaultArchive"]),
    ],
    dependencies: [
        .package(path: "../VaultCore"),
    ],
    targets: [
        .target(
            name: "VaultArchive",
            dependencies: ["VaultCore"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "VaultArchiveTests",
            dependencies: ["VaultArchive"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
