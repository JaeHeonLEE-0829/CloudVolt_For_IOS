import Foundation
import VaultCrypto
import XCTest

/// 스트림 암복호화 재개 이니셜라이저 테스트입니다.
final class VaultStreamResumeTests: XCTestCase {
    private static let sharedCrypt = VaultCrypt(password: "resume-password", password2: "resume-salt")

    private func makePlaintext() -> Data {
        Data((0 ..< 200_000).map { UInt8($0 % 251) })
    }

    func testEncryptorResumeMatchesContinuousEncryption() throws {
        let crypt = Self.sharedCrypt
        let plaintext = makePlaintext()
        let nonce = [UInt8](repeating: 7, count: VaultCryptoModule.nonceByteCount)
        let fullCipher = try crypt.encrypt(plaintext, nonce: nonce)
        let header = fullCipher.subdata(in: 0 ..< VaultCryptoModule.headerByteCount)

        var resumed = try VaultStreamEncryptor(
            keys: crypt.keys,
            existingHeader: header,
            startingBlockIndex: 1
        )
        XCTAssertEqual(resumed.header, header)
        let secondChunkPlain = plaintext.subdata(
            in: VaultCryptoModule.plainChunkByteCount ..< VaultCryptoModule.plainChunkByteCount * 2
        )
        let secondChunkCipher = try resumed.encryptChunk(secondChunkPlain)
        let expectedStart = VaultCryptoModule.headerByteCount + VaultCryptoModule.cipherChunkByteCount
        let expected = fullCipher.subdata(
            in: expectedStart ..< expectedStart + VaultCryptoModule.cipherChunkByteCount
        )
        XCTAssertEqual(secondChunkCipher, expected)
    }

    func testDecryptorResumeMatchesContinuousDecryption() throws {
        let crypt = Self.sharedCrypt
        let plaintext = makePlaintext()
        let fullCipher = try crypt.encrypt(plaintext)
        let header = fullCipher.subdata(in: 0 ..< VaultCryptoModule.headerByteCount)

        var resumed = try VaultStreamDecryptor(keys: crypt.keys, header: header, startingBlockIndex: 2)
        let cipherStart = VaultCryptoModule.headerByteCount + VaultCryptoModule.cipherChunkByteCount * 2
        let thirdChunkCipher = fullCipher.subdata(
            in: cipherStart ..< cipherStart + VaultCryptoModule.cipherChunkByteCount
        )
        let thirdChunkPlain = try resumed.decryptChunk(thirdChunkCipher)
        let plainStart = VaultCryptoModule.plainChunkByteCount * 2
        XCTAssertEqual(
            thirdChunkPlain,
            plaintext.subdata(in: plainStart ..< plainStart + VaultCryptoModule.plainChunkByteCount)
        )
    }

    func testResumeInitializersRejectInvalidInput() throws {
        let crypt = Self.sharedCrypt
        XCTAssertThrowsError(
            try VaultStreamEncryptor(keys: crypt.keys, existingHeader: Data(count: 10), startingBlockIndex: 1)
        )
        XCTAssertThrowsError(
            try VaultStreamDecryptor(
                keys: crypt.keys,
                header: Data(count: VaultCryptoModule.headerByteCount),
                startingBlockIndex: 1
            )
        )
        let header = try VaultStreamEncryptor(keys: crypt.keys).header
        XCTAssertThrowsError(
            try VaultStreamEncryptor(keys: crypt.keys, existingHeader: header, startingBlockIndex: -1)
        )
        XCTAssertThrowsError(
            try VaultStreamDecryptor(keys: crypt.keys, header: header, startingBlockIndex: -1)
        )
    }
}
