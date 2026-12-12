// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VaultCrypto",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "VaultCrypto", targets: ["VaultCrypto"]),
    ],
    targets: [
        .target(
            name: "VaultCrypto",
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "VaultCryptoTests",
            dependencies: ["VaultCrypto"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
