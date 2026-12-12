import VaultAppleAdapters
import XCTest

final class VaultAppleAdaptersTests: XCTestCase {
    func testSharedAppGroupIdentifier() {
        XCTAssertEqual(VaultAppleAdaptersModule.appGroupIdentifier, "group.local.cloudvault")
    }
}
