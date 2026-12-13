// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VaultAppleAdapters",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "VaultAppleAdapters", targets: ["VaultAppleAdapters"]),
    ],
    dependencies: [
        .package(path: "../VaultCore"),
        .package(path: "../VaultCrypto"),
        .package(path: "../DriveClient"),
    ],
    targets: [
        .target(
            name: "VaultAppleAdapters",
            dependencies: ["VaultCore", "VaultCrypto", "DriveClient"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "VaultAppleAdaptersTests",
            dependencies: ["VaultAppleAdapters"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
