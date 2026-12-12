import VaultCrypto
import XCTest

final class VaultCryptoTests: XCTestCase {
    func testCryptSpecificationConstants() {
        XCTAssertEqual(VaultCryptoModule.filenameEncryption, "standard")
        XCTAssertTrue(VaultCryptoModule.directoryNameEncryption)
        XCTAssertEqual(VaultCryptoModule.filenameEncoding, "base32")
        XCTAssertEqual(VaultCryptoModule.headerByteCount, 32)
        XCTAssertEqual(VaultCryptoModule.plainChunkByteCount, 65_536)
        XCTAssertEqual(VaultCryptoModule.cipherChunkByteCount, 65_552)
    }

    func testNameNormalizerComposesHangulJamoToNFC() {
        let decomposed = "\u{1100}\u{1161}"
        let normalized = VaultNameNormalizer().normalizedName(decomposed)
        XCTAssertEqual(normalized, "\u{AC00}")
    }
}
