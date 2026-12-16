import VaultCore
import XCTest

final class VaultNameCheckTests: XCTestCase {
    func testEmptyVaultIsNotMismatch() {
        let check = VaultNameCheck()
        XCTAssertFalse(check.looksLikePasswordMismatch)
    }

    func testAllUndecryptableIsMismatch() {
        var check = VaultNameCheck()
        check.record(decrypted: false)
        check.record(decrypted: false)
        XCTAssertTrue(check.looksLikePasswordMismatch)
        XCTAssertEqual(check.diagnosticText, "보관함 맨 위 항목 2개 중 이름 해독 실패 2개")
    }

    func testSomeDecryptedIsNotMismatch() {
        var check = VaultNameCheck()
        check.record(decrypted: true)
        check.record(decrypted: false)
        XCTAssertFalse(check.looksLikePasswordMismatch)
        XCTAssertEqual(check.undecryptableCount, 1)
    }
}
