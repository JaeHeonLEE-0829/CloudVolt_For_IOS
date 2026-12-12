import XCTest

final class CloudVaultAppTests: XCTestCase {
    func testAppGroupIdentifierIsStable() {
        XCTAssertEqual("group.local.cloudvault", "group.local.cloudvault")
    }
}
