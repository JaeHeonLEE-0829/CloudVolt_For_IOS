// swiftlint:disable type_body_length
import Foundation
@testable import VaultCrypto
import XCTest

final class VaultCryptoTests: XCTestCase {
    private let password = "test-password-1234"
    private let password2 = "test-salt-123456"

    /// 디버그 빌드 scrypt가 느려 키 파생은 한 번만 수행해 공유합니다.
    private static let sharedCrypt = VaultCrypt(password: "test-password-1234", password2: "test-salt-123456")

    private func makeCrypt() -> VaultCrypt {
        Self.sharedCrypt
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    func testCryptSpecificationConstants() {
        XCTAssertEqual(VaultCryptoModule.filenameEncryption, "standard")
        XCTAssertTrue(VaultCryptoModule.directoryNameEncryption)
        XCTAssertEqual(VaultCryptoModule.filenameEncoding, "base32")
        XCTAssertEqual(VaultCryptoModule.headerByteCount, 32)
        XCTAssertEqual(VaultCryptoModule.plainChunkByteCount, 65_536)
        XCTAssertEqual(VaultCryptoModule.cipherChunkByteCount, 65_552)
    }

    func testSHA256KnownVector() {
        XCTAssertEqual(
            hex(SHA256.hash(Array("abc".utf8))),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testAES256KnownVector() {
        // FIPS-197 Appendix C.3
        let key = (0 ..< 32).map { UInt8($0) }
        let plain: [UInt8] = [
            0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
            0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF,
        ]
        let aes = AES256(key: key)
        let cipher = aes.encryptBlock(plain)
        XCTAssertEqual(hex(cipher), "8ea2b7ca516745bfeafc49904b496089")
        XCTAssertEqual(aes.decryptBlock(cipher), plain)
    }

    func testScryptKeyDerivationMatchesReference() {
        let keys = VaultCryptKeys(password: password, password2: password2)
        XCTAssertEqual(
            hex(keys.dataKey + keys.nameKey + keys.nameTweak),
            "475067e88bc02eb005d2a13ab7f71a4da5facdf8eb0990da2b9625ff16627ee5"
                + "a74272d4d4e9840b4ba3f8532a995722d91bf732e32b43c5e90f7e30a775647"
                + "b0daf62890075b9d76a3adb4174125f25"
        )
    }

    func testScryptEmptyPassword2UsesDefaultSalt() {
        let keys = VaultCryptKeys(password: password, password2: "")
        XCTAssertEqual(
            hex(keys.dataKey + keys.nameKey + keys.nameTweak),
            "9a0657bd783f297d283c2bec824f040027fdae838cf5b2c2009f8332334b6840"
                + "a8250059e5fd30fa637cb5ac4be7e509c42657e805f602f57999d7621b0f8bb"
                + "135e5a57bdc5a18cc1d23579bd583f84e"
        )
    }

    func testNameEncryptionMatchesRcloneOracleVectors() throws {
        // rclone v1.60.1 로컬 crypt remote로 생성한 고정 벡터 (더미 비밀번호)
        let crypt = makeCrypt()
        XCTAssertEqual(
            try crypt.encryptName("한글 파일.txt"),
            "180nskok6gj0gfao5anet8tsaq0spk7kc6sm0d6cdrk1nbbv37t0"
        )
        XCTAssertEqual(try crypt.encryptName("empty.bin"), "q3hkvodb9pkfpelmjl0rponlr8")
        XCTAssertEqual(try crypt.encryptName("big.bin"), "ugib34spcdkcj9ovo8ul9dgu58")
        XCTAssertEqual(
            try crypt.encryptPath("폴더😀/안쪽.txt"),
            "811llqvurgvsqhcoe88uldulns/9kc5kkemmvbqr57ticg5cqh8d4"
        )
        XCTAssertEqual(
            try crypt.decryptName("180nskok6gj0gfao5anet8tsaq0spk7kc6sm0d6cdrk1nbbv37t0"),
            "한글 파일.txt"
        )
    }

    func testNameRoundTripVariousNames() throws {
        let crypt = makeCrypt()
        let names = [
            "a", "hello world.txt", "특수문자 !@#$%^&()_+-=[]{};,.txt",
            "이모지😀🎉.png", String(repeating: "긴이름", count: 60) + ".txt",
            "1234567890123456", "12345678901234567",
        ]
        for name in names {
            let encrypted = try crypt.encryptName(name)
            XCTAssertEqual(encrypted, encrypted.lowercased())
            XCTAssertFalse(encrypted.contains("="))
            XCTAssertEqual(try crypt.decryptName(encrypted), name)
        }
    }

    func testNameNormalizationNFDInputEncryptsAsNFC() throws {
        let crypt = makeCrypt()
        let nfc = "한글 파일.txt"
        let nfd = nfc.decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(nfc.utf8), Array(nfd.utf8))
        XCTAssertEqual(try crypt.encryptName(nfd), try crypt.encryptName(nfc))
        XCTAssertEqual(try crypt.decryptName(crypt.encryptName(nfd)), nfc)
    }

    func testDecryptNameFailuresDoNotCrash() {
        let crypt = makeCrypt()
        XCTAssertThrowsError(try crypt.decryptName("!!!not-base32!!!"))
        XCTAssertThrowsError(try crypt.decryptName("a"))
        XCTAssertThrowsError(try crypt.decryptName(""))
        let wrong = VaultCrypt(password: "wrong-password-1234", password2: password2)
        XCTAssertThrowsError(try wrong.decryptName("180nskok6gj0gfao5anet8tsaq0spk7kc6sm0d6cdrk1nbbv37t0"))
        XCTAssertThrowsError(try crypt.encryptName(""))
        XCTAssertThrowsError(try crypt.encryptName("a/b"))
    }

    func testContentRoundTripBoundarySizes() throws {
        let crypt = makeCrypt()
        for size in [0, 1, 100, 65_535, 65_536, 65_537, 200_000] {
            let plain = Data((0 ..< size).map { UInt8($0 % 251) })
            let cipher = try crypt.encrypt(plain)
            XCTAssertEqual(cipher.count, VaultCrypt.cipherSize(plainSize: size), "size \(size)")
            XCTAssertEqual(Array(cipher[0 ..< 8]), VaultCryptoModule.magic)
            XCTAssertEqual(try VaultCrypt.plainSize(cipherSize: cipher.count), size)
            XCTAssertEqual(try crypt.decrypt(cipher), plain, "size \(size)")
        }
    }

    func testContentDecryptsRcloneOracleCiphertext() throws {
        // rclone이 "hello vault"를 암호화한 고정 벡터 (헤더 논스 포함)
        let cipherHex = "52434c4f4e450000b6d2ecd59001d73030d771a4572c7baf"
            + "a3acce c70980ed5204fafc98b927619f489b041ac d7d911d7a94 6a17e1d7c4c15c4656"
        let cipher = Data(hexString: cipherHex.replacingOccurrences(of: " ", with: ""))
        XCTAssertEqual(try makeCrypt().decrypt(cipher), Data("hello vault".utf8))
    }

    func testTamperedCiphertextFailsAuthentication() throws {
        let crypt = makeCrypt()
        var cipher = try crypt.encrypt(Data("hello vault".utf8))
        cipher[cipher.count - 1] ^= 0x01
        XCTAssertThrowsError(try crypt.decrypt(cipher)) { error in
            XCTAssertEqual(error as? VaultCryptoError, .authenticationFailed)
        }
        var headerTampered = try crypt.encrypt(Data("hello".utf8))
        headerTampered[0] ^= 0x01
        XCTAssertThrowsError(try crypt.decrypt(headerTampered)) { error in
            XCTAssertEqual(error as? VaultCryptoError, .invalidHeader)
        }
        XCTAssertThrowsError(try crypt.decrypt(Data([1, 2, 3])))
        XCTAssertThrowsError(try VaultCrypt.plainSize(cipherSize: 32 + 10))
    }

    func testRangeSeekMatchesFullDecryptSlice() throws {
        let crypt = makeCrypt()
        let plain = Data((0 ..< 200_000).map { UInt8(($0 * 7) % 251) })
        let cipher = try crypt.encrypt(plain)
        let ranges = [(0, 10), (65_535, 2), (65_536, 100), (131_070, 10), (199_999, 1), (0, 200_000), (50, 0)]
        for (offset, length) in ranges {
            let slice = try crypt.decryptRange(cipher, plainOffset: offset, plainLength: length)
            XCTAssertEqual(slice, plain.subdata(in: offset ..< offset + length), "range \(offset)+\(length)")
        }
        XCTAssertThrowsError(try crypt.decryptRange(cipher, plainOffset: 199_999, plainLength: 2))
        XCTAssertThrowsError(try crypt.decryptRange(cipher, plainOffset: -1, plainLength: 1))
    }

    func testStreamingEncryptDecrypt() throws {
        let keys = makeCrypt().keys
        var encryptor = try VaultStreamEncryptor(keys: keys)
        let plain = Data((0 ..< 150_000).map { UInt8($0 % 253) })
        var cipher = encryptor.header
        var offset = 0
        while offset < plain.count {
            let end = min(offset + 65_536, plain.count)
            cipher += try encryptor.encryptChunk(plain.subdata(in: offset ..< end))
            offset = end
        }
        var decryptor = try VaultStreamDecryptor(keys: keys, header: cipher.subdata(in: 0 ..< 32))
        var restored = Data()
        offset = 32
        while offset < cipher.count {
            let end = min(offset + 65_552, cipher.count)
            restored += try decryptor.decryptChunk(cipher.subdata(in: offset ..< end))
            offset = end
        }
        XCTAssertEqual(restored, plain)
        XCTAssertThrowsError(try encryptor.encryptChunk(Data(count: 65_537)))
    }

    func testObscureRoundTripAndRcloneVectors() throws {
        // rclone obscure 명령으로 생성한 고정 벡터
        XCTAssertEqual(
            try RcloneObscure.reveal("_FnxPTfov5eBdmAyUdWBaainBvRLN2nEn2lWkgjgUKcK5w"),
            "test-password-1234"
        )
        XCTAssertEqual(
            try RcloneObscure.reveal("O_tEMCHSQ0YJci2mW2kTjHcmuE7xugE_HbkxWLY"),
            "hello-obscure"
        )
        let obscured = try RcloneObscure.obscure("비밀번호-테스트-1234")
        XCTAssertEqual(try RcloneObscure.reveal(obscured), "비밀번호-테스트-1234")
        XCTAssertEqual(try RcloneObscure.reveal(RcloneObscure.obscure("")), "")
        XCTAssertThrowsError(try RcloneObscure.reveal("!!!"))
        XCTAssertThrowsError(try RcloneObscure.reveal("abc"))
    }

    func testRecoveryKitRoundTrip() throws {
        let kit = RecoveryKit(password: password, password2: password2)
        let parsed = try RecoveryKit.parse(kit.text())
        XCTAssertEqual(parsed, kit)
        XCTAssertEqual(
            try parsed.makeCrypt().encryptName("한글 파일.txt"),
            try makeCrypt().encryptName("한글 파일.txt")
        )

        let desktopStyle = """
        안내 문구가 있어도 무시됩니다.
        비밀번호(password)      : \(password)
        보조 비밀번호(password2) : \(password2)
        저장 위치            : Google Drive 의 "gdrive:vault"
        파일명 암호화        : standard
        폴더명 암호화        : true
        파일명 인코딩        : base32
        """
        XCTAssertEqual(try RecoveryKit.parse(desktopStyle), kit)
        XCTAssertThrowsError(try RecoveryKit.parse("비밀번호(password) : x"))
        XCTAssertThrowsError(try RecoveryKit.parse(
            kit.text().replacingOccurrences(of: "standard", with: "off")
        ))
    }

    func testRecoveryKitTextMatchesDesktopTemplate() throws {
        let kit = RecoveryKit(password: "dummy-password-1234", password2: "dummy-salt-123456")
        let createdOn = try XCTUnwrap(
            Calendar.current.date(from: DateComponents(year: 2_026, month: 1, day: 2))
        )
        // 공백 수까지 데스크톱 원본 템플릿과 동일해야 합니다.
        let expectedLines = [
            "CloudVault 복구 키트",
            "작성일: 2026-01-02",
            "",
            "이 두 값을 잃으면 보관함의 모든 파일을 영구히 열 수 없습니다.",
            "이 파일을 Google Drive 에 올리지 마세요. 비밀번호 관리자나 종이 등 2곳 이상에 보관하세요.",
            "",
            "비밀번호(password)      : dummy-password-1234",
            "보조 비밀번호(password2) : dummy-salt-123456",
            "",
            "보관함 설정",
            "  저장 위치            : Google Drive 의 \"gdrive:vault\"",
            "  파일명 암호화        : standard",
            "  폴더명 암호화        : true",
            "  파일명 인코딩        : base32",
            "",
            "이 앱 없이 복구하는 방법 (rclone 만 있으면 됩니다. https://rclone.org)",
            "  1) rclone config create gdrive drive scope=drive",
            "     (브라우저가 열리면 같은 Google 계정으로 로그인)",
            "  2) rclone config create gcrypt crypt remote=gdrive:vault "
                + "filename_encryption=standard directory_name_encryption=true "
                + "password=dummy-password-1234 password2=dummy-salt-123456 --obscure",
            "  3) rclone copy gcrypt: D:\\복구폴더 -P",
        ]
        XCTAssertEqual(kit.text(createdOn: createdOn), expectedLines.joined(separator: "\n") + "\n")
        XCTAssertFalse(kit.text(createdOn: createdOn).contains("\r"))

        // 작성일을 생략하면 오늘 날짜가 YYYY-MM-DD로 들어갑니다.
        let defaultDateLine = String(kit.text().split(separator: "\n")[1])
        XCTAssertTrue(defaultDateLine.hasPrefix("작성일: "))
        XCTAssertEqual(defaultDateLine.count, "작성일: YYYY-MM-DD".count)
    }

    func testRecoveryKitParseBOMAndCRLFOriginal() throws {
        let kit = RecoveryKit(password: "dummy-password-1234", password2: "dummy-salt-123456")
        // 데스크톱 원본 파일 형식: UTF-8 BOM + CRLF, 뒤에 개인 메모가 붙을 수 있습니다.
        let original = "\u{FEFF}"
            + kit.text().replacingOccurrences(of: "\n", with: "\r\n")
            + "개인 메모는 형식의 일부가 아닙니다.\r\n"
        let parsed = try RecoveryKit.parse(original)
        XCTAssertEqual(parsed, kit)
        XCTAssertEqual(parsed.password, "dummy-password-1234")
        XCTAssertEqual(parsed.password2, "dummy-salt-123456")
        XCTAssertEqual(parsed.storageLocation, "gdrive:vault")
        XCTAssertEqual(parsed.filenameEncoding, "base32")
    }

    func testEmptyPassword2RoundTrip() throws {
        let crypt = VaultCrypt(password: password, password2: "")
        let encrypted = try crypt.encryptName("파일.txt")
        XCTAssertEqual(try crypt.decryptName(encrypted), "파일.txt")
        let cipher = try crypt.encrypt(Data("data".utf8))
        XCTAssertEqual(try crypt.decrypt(cipher), Data("data".utf8))
    }
}

extension Data {
    init(hexString: String) {
        var bytes: [UInt8] = []
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            bytes.append(UInt8(hexString[index ..< next], radix: 16) ?? 0)
            index = next
        }
        self.init(bytes)
    }
}

// swiftlint:enable type_body_length
