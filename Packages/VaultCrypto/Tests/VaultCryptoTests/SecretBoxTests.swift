@testable import VaultCrypto
import XCTest

/// 파일 내용 암복호화의 빠른 구현이 표준과 같은지 확인합니다(이슈 #12).
final class SecretBoxTests: XCTestCase {
    /// RFC 8439 2.5.2의 Poly1305 시험값입니다(16바이트로 나누어떨어지지 않는 길이).
    func testPoly1305MatchesRFC8439() {
        let key: [UInt8] = [
            0x85, 0xD6, 0xBE, 0x78, 0x57, 0x55, 0x6D, 0x33, 0x7F, 0x44, 0x52, 0xFE, 0x42, 0xD5, 0x06, 0xA8,
            0x01, 0x03, 0x80, 0x8A, 0xFB, 0x0D, 0xB2, 0xFD, 0x4A, 0xBF, 0xF6, 0xAF, 0x41, 0x49, 0xF5, 0x1B,
        ]
        let expected: [UInt8] = [
            0xA8, 0x06, 0x1D, 0xC1, 0x30, 0x51, 0x36, 0xC6, 0xC2, 0x2B, 0x8B, 0xAF, 0x0C, 0x01, 0x27, 0xA9,
        ]
        XCTAssertEqual(Poly1305.tag(message: Array("Cryptographic Forum Research Group".utf8), key: key), expected)
    }

    /// 4블록(256바이트) 묶음 경계와 관계없이 키스트림이 이어져야 합니다.
    func testKeystreamPrefixIsStableAcrossLengths() {
        let key = (0 ..< 32).map { UInt8($0) }
        let nonce = (0 ..< 24).map { UInt8($0 * 3) }
        let long = Salsa.xsalsa20Stream(key: key, nonce24: nonce, length: 1_024)
        XCTAssertEqual(Set((0 ..< 16).map { Array(long[$0 * 64 ..< ($0 + 1) * 64]) }).count, 16)
        for length in [0, 1, 63, 64, 65, 255, 256, 257, 1_000] {
            let short = Salsa.xsalsa20Stream(key: key, nonce24: nonce, length: length)
            XCTAssertEqual(short, Array(long[0 ..< length]))
        }
    }

    func testTamperedCiphertextIsRejected() throws {
        let key = [UInt8](repeating: 7, count: 32)
        let nonce = [UInt8](repeating: 9, count: 24)
        for length in [1, 15, 16, 17, 300, 65_536] {
            let message = (0 ..< length).map { UInt8(truncatingIfNeeded: $0) }
            var sealed = SecretBox.seal(message: message, key: key, nonce: nonce)
            XCTAssertEqual(try SecretBox.open(ciphertext: sealed, key: key, nonce: nonce), message)
            sealed[sealed.count - 1] ^= 1
            XCTAssertThrowsError(try SecretBox.open(ciphertext: sealed, key: key, nonce: nonce))
        }
    }
}
