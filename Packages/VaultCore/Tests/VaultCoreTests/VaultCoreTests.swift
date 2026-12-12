import VaultCore
import XCTest

final class VaultCoreTests: XCTestCase {
    func testSharedContainerAndFavoriteLimits() {
        XCTAssertEqual(VaultCoreModule.appGroupIdentifier, "group.local.cloudvault")
        XCTAssertEqual(VaultCoreModule.maximumFavoriteFolders, 500)
        XCTAssertEqual(VaultCoreModule.maximumFavoriteItems, 5_000)
        XCTAssertEqual(VaultCoreModule.maximumFavoriteDepth, 8)
        XCTAssertEqual(VaultCoreModule.maximumFavoriteFolderNameLength, 60)
    }

    func testItemSummaryNormalizesNameToNFC() {
        let item = VaultItemSummary(
            id: "item-1",
            name: "\u{1100}\u{1161}.txt",
            isDirectory: false,
            size: 12
        )
        XCTAssertEqual(item.name, "\u{AC00}.txt")
    }
}
