// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VaultUI",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "VaultUI", targets: ["VaultUI"]),
    ],
    dependencies: [
        .package(path: "../VaultCore"),
    ],
    targets: [
        .target(
            name: "VaultUI",
            dependencies: ["VaultCore"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "VaultUITests",
            dependencies: ["VaultUI"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
