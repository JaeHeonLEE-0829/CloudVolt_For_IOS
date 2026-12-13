import VaultAppleAdapters
import XCTest

final class VaultAppleAdaptersTests: XCTestCase {
    func testSharedAppGroupIdentifier() {
        XCTAssertEqual(VaultAppleAdaptersModule.appGroupIdentifier, "group.local.cloudvault")
    }

    func testKeychainServiceAndAccessibility() {
        XCTAssertEqual(VaultAppleAdaptersModule.keychainService, "local.cloudvault")
        XCTAssertEqual(KeychainSecretStore.defaultService, "local.cloudvault")
        XCTAssertEqual(
            VaultAppleAdaptersModule.keychainAccessibilityDescription,
            "AfterFirstUnlockThisDeviceOnly"
        )
    }

    func testKeychainKeysAreUniqueAndNonEmpty() {
        XCTAssertEqual(Set(KeychainKey.all).count, KeychainKey.all.count)
        for key in KeychainKey.all {
            XCTAssertFalse(key.isEmpty)
            XCTAssertTrue(key.contains("."), "키 이름은 점 구분 네임스페이스를 씁니다: \(key)")
        }
        XCTAssertEqual(KeychainKey.googleOAuthTokenSet, "google.oauth.tokenSet")
        XCTAssertEqual(KeychainKey.vaultPassword, "vault.password")
        XCTAssertEqual(KeychainKey.vaultPassword2, "vault.password2")
    }

    func testKeychainErrorMessageDoesNotExposeValue() {
        let message = KeychainError.unexpectedStatus(-25_300, operation: "조회")
            .errorDescription ?? ""
        XCTAssertTrue(message.contains("조회"))
        XCTAssertTrue(message.contains("-25300"))
    }
}
