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
        .package(path: "../DriveClient"),
        .package(path: "../VaultCore"),
        .package(path: "../VaultCrypto"),
    ],
    targets: [
        .target(
            name: "VaultUI",
            dependencies: ["VaultCore", "VaultCrypto"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "VaultUITests",
            dependencies: ["DriveClient", "VaultUI", "VaultCore"],
            resources: [
                .copy("Fixtures"),
            ],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
