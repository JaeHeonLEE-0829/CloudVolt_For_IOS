import VaultUI
import XCTest

final class VaultUITests: XCTestCase {
    func testDesignTokens() {
        XCTAssertEqual(CloudVaultDesignTokens.primaryAccentHex, "#2C62D6")
        _ = CloudVaultPlaceholderView()
    }
}
