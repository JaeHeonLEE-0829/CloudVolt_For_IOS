// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VaultMedia",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "VaultMedia", targets: ["VaultMedia"]),
    ],
    dependencies: [
        .package(path: "../VaultCrypto"),
        .package(path: "../VaultCore"),
    ],
    targets: [
        .target(
            name: "VaultMedia",
            dependencies: ["VaultCrypto", "VaultCore"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "VaultMediaTests",
            dependencies: ["VaultMedia"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
