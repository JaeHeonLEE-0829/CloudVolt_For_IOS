import Foundation

/// 압축 파일에 맞는 것이 확인된 비밀번호. 값은 이 모듈 밖에서 볼 수 없다.
public struct ArchivePassword: Sendable {
    let bytes: [UInt8]

    /// 같은 글자를 압축 프로그램들이 바이트로 바꾸는 방식들. UTF-8이 먼저다.
    static func candidates(for text: String) -> [ArchivePassword] {
        let utf8 = ArchivePassword(bytes: Array(text.utf8))
        guard let cp949 = LegacyEncodingTables.encodeCP949(text), cp949 != utf8.bytes else {
            return [utf8]
        }
        return [utf8, ArchivePassword(bytes: cp949)]
    }
}

/// ZIP 항목 하나의 내용을 앞에서부터 차례로 복호화한다.
protocol ZipDecryptor: AnyObject {
    /// 암호화 헤더를 뺀 압축 데이터의 위치.
    var contents: Range<Int> { get }
    /// 다음 조각을 푼다. 마지막 조각이 아니면 길이가 16의 배수여야 한다.
    func decrypt(_ chunk: inout [UInt8])
    /// 내용을 다 읽은 뒤 변조되지 않았는지 확인한다.
    func finish(from data: Data) throws
}

enum ZipDecryption {
    /// 비밀번호가 맞지 않으면 `ArchiveError.wrongPassword`를 던진다. ZipCrypto는 틀린
    /// 비밀번호도 우연히 통과할 수 있어, 풀어서 CRC까지 맞아야 맞는 비밀번호다.
    static func makeDecryptor(
        password: ArchivePassword,
        info: ZipEntryInfo,
        entry: ArchiveEntry,
        data: Data,
        range: Range<Int>
    ) throws -> any ZipDecryptor {
        guard info.flags & 0x0040 == 0 else {
            throw ArchiveError.unsupportedFeature("PKWARE 강력 암호화")
        }
        if info.isAES {
            guard let aes = info.aes else {
                throw ArchiveError.corrupt("AES 확장 필드가 올바르지 않습니다.")
            }
            return try ZipAESDecryptor(
                password: password, strength: aes.strength, data: data, range: range, entryPath: entry.path
            )
        }
        return try ZipCryptoDecryptor(
            password: password, info: info, crc32: entry.crc32 ?? 0, data: data, range: range, entryPath: entry.path
        )
    }
}

/// 전통 PKWARE 암호화(ZipCrypto).
private final class ZipCryptoDecryptor: ZipDecryptor {
    private static let headerByteCount = 12

    let contents: Range<Int>
    private var key0: UInt32 = 0x1234_5678
    private var key1: UInt32 = 0x2345_6789
    private var key2: UInt32 = 0x3456_7890

    init(
        password: ArchivePassword,
        info: ZipEntryInfo,
        crc32: UInt32,
        data: Data,
        range: Range<Int>,
        entryPath: String
    ) throws {
        guard range.count >= Self.headerByteCount else {
            throw ArchiveError.truncated("암호화 헤더가 잘렸습니다.")
        }
        contents = range.lowerBound + Self.headerByteCount ..< range.upperBound
        for byte in password.bytes {
            updateKeys(byte)
        }
        var header = Array(data[range.lowerBound ..< contents.lowerBound])
        decrypt(&header)
        // 압축 프로그램에 따라 CRC나 수정 시각의 윗바이트를 적는다.
        let checks = [UInt8(truncatingIfNeeded: crc32 >> 24), UInt8(truncatingIfNeeded: info.modificationTime >> 8)]
        guard checks.contains(header[Self.headerByteCount - 1]) else {
            throw ArchiveError.wrongPassword(entryPath: entryPath)
        }
    }

    func decrypt(_ chunk: inout [UInt8]) {
        for index in chunk.indices {
            let mask = (key2 | 2) & 0xFFFF
            let byte = chunk[index] ^ UInt8(truncatingIfNeeded: (mask &* (mask ^ 1)) >> 8)
            chunk[index] = byte
            updateKeys(byte)
        }
    }

    func finish(from _: Data) {}

    private func updateKeys(_ byte: UInt8) {
        key0 = ArchiveCRC32.update(key0, with: byte)
        key1 = (key1 &+ (key0 & 0xFF)) &* 134_775_813 &+ 1
        key2 = ArchiveCRC32.update(key2, with: UInt8(truncatingIfNeeded: key1 >> 24))
    }
}

/// WinZip AES(AE-1/AE-2): 소금값, 확인 값 2바이트, 암호문, HMAC 앞 10바이트 순서다.
private final class ZipAESDecryptor: ZipDecryptor {
    private static let macByteCount = 10

    let contents: Range<Int>
    private let cipher: AESBlockEncryptor
    private var mac: HMACSHA1
    private var counter: UInt64 = 0
    private var processedByteCount = 0

    /// - Parameter strength: 1, 2, 3이 AES-128, 192, 256이다.
    init(
        password: ArchivePassword,
        strength: Int,
        data: Data,
        range: Range<Int>,
        entryPath: String
    ) throws {
        let saltByteCount = 4 + 4 * strength
        let keyByteCount = 8 + 8 * strength
        guard range.count >= saltByteCount + 2 + Self.macByteCount else {
            throw ArchiveError.truncated("AES 헤더가 잘렸습니다.")
        }
        let saltEnd = range.lowerBound + saltByteCount
        contents = saltEnd + 2 ..< range.upperBound - Self.macByteCount
        let derived = HMACSHA1.pbkdf2(
            password: password.bytes,
            salt: Array(data[range.lowerBound ..< saltEnd]),
            rounds: 1_000,
            byteCount: keyByteCount * 2 + 2
        )
        guard derived[(keyByteCount * 2)...].elementsEqual(data[saltEnd ..< saltEnd + 2]) else {
            throw ArchiveError.wrongPassword(entryPath: entryPath)
        }
        cipher = AESBlockEncryptor(key: Array(derived[..<keyByteCount]))
        mac = HMACSHA1(key: Array(derived[keyByteCount ..< keyByteCount * 2]))
    }

    func decrypt(_ chunk: inout [UInt8]) {
        mac.update(chunk)
        processedByteCount += chunk.count
        // CTR 모드. 카운터는 1부터 세는 리틀엔디언이다.
        var keyStream = [UInt8](repeating: 0, count: (chunk.count + 15) / 16 * 16)
        for start in stride(from: 0, to: keyStream.count, by: 16) {
            counter += 1
            for index in 0 ..< 8 {
                keyStream[start + index] = UInt8(truncatingIfNeeded: counter >> UInt64(8 * index))
            }
        }
        cipher.encrypt(&keyStream)
        for index in chunk.indices {
            chunk[index] ^= keyStream[index]
        }
    }

    func finish(from data: Data) throws {
        // 압축 스트림이 끝난 뒤 남은 바이트도 인증 대상이다.
        data.forEachChunk(in: contents.lowerBound + processedByteCount ..< contents.upperBound) { mac.update($0) }
        let stored = data[contents.upperBound ..< contents.upperBound + Self.macByteCount]
        guard mac.finalize().prefix(Self.macByteCount).elementsEqual(stored) else {
            throw ArchiveError.corrupt("AES 인증 값이 일치하지 않습니다.")
        }
    }
}
