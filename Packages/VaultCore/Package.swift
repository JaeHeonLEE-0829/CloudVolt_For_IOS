// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VaultCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "VaultCore", targets: ["VaultCore"]),
    ],
    dependencies: [
        .package(path: "../VaultCrypto"),
        .package(path: "../DriveClient"),
    ],
    targets: [
        .target(
            name: "VaultCore",
            dependencies: ["VaultCrypto", "DriveClient"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "VaultCoreTests",
            dependencies: ["VaultCore"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
