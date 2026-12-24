// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VaultArchiveNative",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "VaultArchiveNative", targets: ["VaultArchiveNative"]),
    ],
    targets: [
        .target(
            name: "VaultArchiveNative",
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "VaultArchiveNativeTests",
            dependencies: ["VaultArchiveNative"],
            resources: [.copy("Fixtures")],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
