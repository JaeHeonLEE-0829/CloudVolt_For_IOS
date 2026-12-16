import Foundation

/// rclone crypt 파일명·파일 내용 암복호화 코어입니다.
///
/// 모든 연산은 순수 Swift로 수행되며 Apple 전용 프레임워크를 사용하지 않습니다.
/// 파일명 암호화 입력은 항상 Unicode NFC로 정규화됩니다.
public struct VaultCrypt: Sendable {
    public let keys: VaultCryptKeys
    private let normalizer = VaultNameNormalizer()

    public init(keys: VaultCryptKeys) {
        self.keys = keys
    }

    public init(password: String, password2: String) {
        keys = VaultCryptKeys(password: password, password2: password2)
    }

    // MARK: - 이름 암복호화

    /// 단일 파일/폴더 이름 세그먼트를 암호화합니다.
    public func encryptName(_ name: String) throws -> String {
        let normalized = normalizer.normalizedName(name)
        guard !normalized.isEmpty, !normalized.contains("/") else {
            throw VaultCryptoError.invalidName
        }
        var plain = Array(normalized.utf8)
        let padding = 16 - (plain.count % 16)
        plain += [UInt8](repeating: UInt8(padding), count: padding)
        let cipher = EME.encrypt(key: keys.nameKey, tweak: keys.nameTweak, plaintext: plain)
        return Base32.encode(cipher)
    }

    /// 단일 암호화 이름 세그먼트를 복호화합니다.
    public func decryptName(_ encryptedName: String) throws -> String {
        let cipher = try Base32.decode(encryptedName)
        guard !cipher.isEmpty, cipher.count % 16 == 0 else {
            throw VaultCryptoError.invalidEncryptedName
        }
        let padded = EME.decrypt(key: keys.nameKey, tweak: keys.nameTweak, ciphertext: cipher)
        guard let padding = padded.last, padding >= 1, padding <= 16, Int(padding) <= padded.count else {
            throw VaultCryptoError.invalidEncryptedName
        }
        let paddingBytes = padded.suffix(Int(padding))
        guard paddingBytes.allSatisfy({ $0 == padding }) else {
            throw VaultCryptoError.invalidEncryptedName
        }
        let plain = Array(padded.dropLast(Int(padding)))
        guard let name = String(bytes: plain, encoding: .utf8), !name.isEmpty, !name.contains("/") else {
            throw VaultCryptoError.invalidEncryptedName
        }
        return normalizer.normalizedName(name)
    }

    /// 슬래시로 구분된 경로의 각 세그먼트를 독립적으로 암호화합니다.
    public func encryptPath(_ path: String) throws -> String {
        guard !path.isEmpty else { throw VaultCryptoError.invalidName }
        return try path.split(separator: "/", omittingEmptySubsequences: false)
            .map { try encryptName(String($0)) }
            .joined(separator: "/")
    }

    /// 슬래시로 구분된 암호화 경로의 각 세그먼트를 독립적으로 복호화합니다.
    public func decryptPath(_ path: String) throws -> String {
        guard !path.isEmpty else { throw VaultCryptoError.invalidEncryptedName }
        return try path.split(separator: "/", omittingEmptySubsequences: false)
            .map { try decryptName(String($0)) }
            .joined(separator: "/")
    }

    // MARK: - 파일 내용 암복호화

    /// 전체 데이터를 한 번에 암호화합니다. 큰 파일은 스트리밍 API를 사용하세요.
    /// - Parameter nonce: 테스트용 고정 논스(24바이트). 생략하면 무작위 논스를 씁니다.
    public func encrypt(_ plaintext: Data, nonce: [UInt8]? = nil) throws -> Data {
        var encryptor = try VaultStreamEncryptor(keys: keys, nonce: nonce)
        var output = encryptor.header
        var offset = 0
        while offset < plaintext.count {
            let end = min(offset + VaultCryptoModule.plainChunkByteCount, plaintext.count)
            output += try encryptor.encryptChunk(plaintext.subdata(in: offset ..< end))
            offset = end
        }
        return output
    }

    /// 전체 암호문을 한 번에 복호화합니다. 큰 파일은 스트리밍 API를 사용하세요.
    public func decrypt(_ ciphertext: Data) throws -> Data {
        guard ciphertext.count >= VaultCryptoModule.headerByteCount else {
            throw VaultCryptoError.truncatedCiphertext
        }
        var decryptor = try VaultStreamDecryptor(
            keys: keys,
            header: ciphertext.subdata(in: 0 ..< VaultCryptoModule.headerByteCount)
        )
        var output = Data()
        var offset = VaultCryptoModule.headerByteCount
        while offset < ciphertext.count {
            let end = min(offset + VaultCryptoModule.cipherChunkByteCount, ciphertext.count)
            output += try decryptor.decryptChunk(ciphertext.subdata(in: offset ..< end))
            offset = end
        }
        return output
    }

    /// 암호문 크기에서 평문 크기를 계산합니다.
    public static func plainSize(cipherSize: Int) throws -> Int {
        guard cipherSize >= VaultCryptoModule.headerByteCount else {
            throw VaultCryptoError.truncatedCiphertext
        }
        let body = cipherSize - VaultCryptoModule.headerByteCount
        let blocks = body / VaultCryptoModule.cipherChunkByteCount
        let remainder = body % VaultCryptoModule.cipherChunkByteCount
        if remainder > 0, remainder <= VaultCryptoModule.authenticationTagByteCount {
            throw VaultCryptoError.truncatedCiphertext
        }
        let lastPlain = remainder == 0 ? 0 : remainder - VaultCryptoModule.authenticationTagByteCount
        return blocks * VaultCryptoModule.plainChunkByteCount + lastPlain
    }

    /// 평문 크기에서 암호문 크기를 계산합니다.
    public static func cipherSize(plainSize: Int) -> Int {
        guard plainSize > 0 else { return VaultCryptoModule.headerByteCount }
        let blocks = (plainSize + VaultCryptoModule.plainChunkByteCount - 1)
            / VaultCryptoModule.plainChunkByteCount
        return VaultCryptoModule.headerByteCount + plainSize
            + blocks * VaultCryptoModule.authenticationTagByteCount
    }

    /// 평문 범위를 복호화하기 위해 필요한 암호문 바이트 범위입니다.
    /// 원격 Range 요청으로 이 구간만 받아 `decryptRange`에 넘길 수 있습니다.
    public static func cipherRange(plainOffset: Int, plainLength: Int, cipherSize: Int) throws -> Range<Int> {
        let totalPlain = try plainSize(cipherSize: cipherSize)
        guard plainOffset >= 0, plainLength >= 0, plainOffset + plainLength <= totalPlain else {
            throw VaultCryptoError.invalidRange
        }
        if plainLength == 0 {
            let position = VaultCryptoModule.headerByteCount
                + (plainOffset / VaultCryptoModule.plainChunkByteCount) * VaultCryptoModule.cipherChunkByteCount
            return position ..< position
        }
        let firstBlock = plainOffset / VaultCryptoModule.plainChunkByteCount
        let lastBlock = (plainOffset + plainLength - 1) / VaultCryptoModule.plainChunkByteCount
        let start = VaultCryptoModule.headerByteCount + firstBlock * VaultCryptoModule.cipherChunkByteCount
        let end = min(
            cipherSize,
            VaultCryptoModule.headerByteCount + (lastBlock + 1) * VaultCryptoModule.cipherChunkByteCount
        )
        return start ..< end
    }

    /// 전체 암호문을 메모리에 둔 상태에서 임의 평문 범위를 O(필요 블록 수)로 복호화합니다.
    public func decryptRange(_ ciphertext: Data, plainOffset: Int, plainLength: Int) throws -> Data {
        let range = try Self.cipherRange(
            plainOffset: plainOffset,
            plainLength: plainLength,
            cipherSize: ciphertext.count
        )
        guard plainLength > 0 else { return Data() }
        let header = ciphertext.subdata(in: 0 ..< VaultCryptoModule.headerByteCount)
        let nonce = try Self.nonce(fromHeader: header)
        let firstBlock = plainOffset / VaultCryptoModule.plainChunkByteCount
        var decryptor = VaultStreamDecryptor(keys: keys, nonce: nonce, startingBlockIndex: firstBlock)
        var plain = Data()
        var offset = range.lowerBound
        while offset < range.upperBound {
            let end = min(offset + VaultCryptoModule.cipherChunkByteCount, range.upperBound)
            plain += try decryptor.decryptChunk(ciphertext.subdata(in: offset ..< end))
            offset = end
        }
        let inBlockOffset = plainOffset % VaultCryptoModule.plainChunkByteCount
        return plain.subdata(in: inBlockOffset ..< inBlockOffset + plainLength)
    }

    static func nonce(fromHeader header: Data) throws -> [UInt8] {
        guard header.count == VaultCryptoModule.headerByteCount, Array(header[0 ..< 8]) == VaultCryptoModule.magic else {
            throw VaultCryptoError.invalidHeader
        }
        return Array(header[8 ..< 32])
    }

    static func chunkNonce(initialNonce: [UInt8], blockIndex: Int) -> [UInt8] {
        var nonce = initialNonce
        var carry = UInt64(blockIndex)
        var position = 0
        while carry > 0, position < nonce.count {
            let sum = UInt64(nonce[position]) + (carry & 0xFF)
            nonce[position] = UInt8(sum & 0xFF)
            carry = (carry >> 8) + (sum >> 8)
            position += 1
        }
        return nonce
    }
}

/// 64KiB 청크 단위 스트리밍 암호화기입니다. 피크 메모리는 청크 크기로 제한됩니다.
public struct VaultStreamEncryptor: Sendable {
    public let header: Data
    private let keys: VaultCryptKeys
    private let initialNonce: [UInt8]
    private var blockIndex = 0

    public init(keys: VaultCryptKeys, nonce: [UInt8]? = nil) throws {
        if let nonce, nonce.count != VaultCryptoModule.nonceByteCount {
            throw VaultCryptoError.invalidNonceLength
        }
        var generator = SystemRandomNumberGenerator()
        let resolvedNonce = nonce ?? (0 ..< VaultCryptoModule.nonceByteCount).map { _ in
            UInt8.random(in: UInt8.min ... UInt8.max, using: &generator)
        }
        self.keys = keys
        initialNonce = resolvedNonce
        header = Data(VaultCryptoModule.magic + resolvedNonce)
    }

    /// 중단된 업로드를 이어서 암호화합니다.
    ///
    /// `existingHeader`는 처음 업로드 때 쓴 32바이트 헤더이고,
    /// `startingBlockIndex`는 이미 보낸 평문 바이트 수를 64KiB로 나눈 값입니다.
    /// 재개 지점은 반드시 64KiB 평문 청크 경계여야 합니다.
    public init(keys: VaultCryptKeys, existingHeader: Data, startingBlockIndex: Int) throws {
        guard startingBlockIndex >= 0 else {
            throw VaultCryptoError.invalidRange
        }
        self.keys = keys
        initialNonce = try VaultCrypt.nonce(fromHeader: existingHeader)
        header = existingHeader
        blockIndex = startingBlockIndex
    }

    /// 평문 청크(최대 64KiB)를 암호화합니다. 마지막 청크가 아닌 청크는 정확히 64KiB여야 합니다.
    public mutating func encryptChunk(_ plaintext: Data) throws -> Data {
        guard plaintext.count <= VaultCryptoModule.plainChunkByteCount else {
            throw VaultCryptoError.invalidChunkSize
        }
        let nonce = VaultCrypt.chunkNonce(initialNonce: initialNonce, blockIndex: blockIndex)
        blockIndex += 1
        return Data(SecretBox.seal(message: Array(plaintext), key: keys.dataKey, nonce: nonce))
    }
}

/// 64KiB 청크 단위 스트리밍 복호화기입니다.
public struct VaultStreamDecryptor: Sendable {
    private let keys: VaultCryptKeys
    private let initialNonce: [UInt8]
    private var blockIndex: Int

    public init(keys: VaultCryptKeys, header: Data) throws {
        self.keys = keys
        initialNonce = try VaultCrypt.nonce(fromHeader: header)
        blockIndex = 0
    }

    /// 중단된 다운로드를 임의 블록부터 이어서 복호화합니다.
    ///
    /// `startingBlockIndex`는 재개할 평문 오프셋을 64KiB로 나눈 값입니다.
    /// 블록 중간부터 이어받을 때는 호출자가 앞부분 평문을 버려야 합니다.
    public init(keys: VaultCryptKeys, header: Data, startingBlockIndex: Int) throws {
        guard startingBlockIndex >= 0 else {
            throw VaultCryptoError.invalidRange
        }
        self.keys = keys
        initialNonce = try VaultCrypt.nonce(fromHeader: header)
        blockIndex = startingBlockIndex
    }

    init(keys: VaultCryptKeys, nonce: [UInt8], startingBlockIndex: Int) {
        self.keys = keys
        initialNonce = nonce
        blockIndex = startingBlockIndex
    }

    /// 암호문 청크(태그 포함 최대 65,552바이트)를 복호화합니다.
    public mutating func decryptChunk(_ ciphertext: Data) throws -> Data {
        guard ciphertext.count > VaultCryptoModule.authenticationTagByteCount,
              ciphertext.count <= VaultCryptoModule.cipherChunkByteCount
        else {
            throw VaultCryptoError.invalidChunkSize
        }
        let nonce = VaultCrypt.chunkNonce(initialNonce: initialNonce, blockIndex: blockIndex)
        blockIndex += 1
        return try Data(SecretBox.open(ciphertext: Array(ciphertext), key: keys.dataKey, nonce: nonce))
    }
}

/// NaCl SecretBox (XSalsa20-Poly1305) 내부 구현.
enum SecretBox {
    static func seal(message: [UInt8], key: [UInt8], nonce: [UInt8]) -> [UInt8] {
        let stream = Salsa.xsalsa20Stream(key: key, nonce24: nonce, length: 32 + message.count)
        let polyKey = Array(stream[0 ..< 32])
        let ciphertext = xor(message, keystream: stream)
        let tag = Poly1305.tag(message: ciphertext, key: polyKey)
        return tag + ciphertext
    }

    static func open(ciphertext: [UInt8], key: [UInt8], nonce: [UInt8]) throws -> [UInt8] {
        guard ciphertext.count >= 16 else { throw VaultCryptoError.truncatedCiphertext }
        let tag = Array(ciphertext[0 ..< 16])
        let body = Array(ciphertext[16...])
        let stream = Salsa.xsalsa20Stream(key: key, nonce24: nonce, length: 32 + body.count)
        let polyKey = Array(stream[0 ..< 32])
        let expectedTag = Poly1305.tag(message: body, key: polyKey)
        var difference: UInt8 = 0
        for index in 0 ..< 16 { difference |= tag[index] ^ expectedTag[index] }
        guard difference == 0 else { throw VaultCryptoError.authenticationFailed }
        return xor(body, keystream: stream)
    }

    /// 앞 32바이트(Poly1305 키)를 건너뛴 키스트림과 XOR합니다.
    private static func xor(_ input: [UInt8], keystream: [UInt8]) -> [UInt8] {
        precondition(keystream.count == input.count + 32)
        return Array(unsafeUninitializedCapacity: input.count) { output, initializedCount in
            input.withUnsafeBufferPointer { input in
                keystream.withUnsafeBufferPointer { keystream in
                    for index in 0 ..< input.count {
                        output[index] = input[index] ^ keystream[index + 32]
                    }
                }
            }
            initializedCount = input.count
        }
    }
}
