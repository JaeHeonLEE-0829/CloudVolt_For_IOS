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
        // 시스템 SQLite3 C API의 최소 선언 shim입니다. GRDB 같은 외부 의존성 없이
        // Linux(libsqlite3)와 Apple SDK(libsqlite3) 양쪽에서 링크됩니다.
        .target(
            name: "CSQLite3",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .target(
            name: "VaultCore",
            dependencies: ["VaultCrypto", "DriveClient", "CSQLite3"],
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
