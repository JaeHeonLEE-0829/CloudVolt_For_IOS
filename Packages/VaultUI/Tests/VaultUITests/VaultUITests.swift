import VaultUI
import XCTest

final class VaultUITests: XCTestCase {
    @MainActor
    func testDesignTokens() {
        XCTAssertEqual(CloudVaultDesignTokens.primaryAccentHex, "#2C55C8")
        _ = CloudVaultPlaceholderView()
    }
}
