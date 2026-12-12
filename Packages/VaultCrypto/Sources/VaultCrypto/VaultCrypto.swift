import Foundation

/// 데스크톱 CloudVault와 바이트 단위로 호환되어야 하는 `rclone crypt` 규격 상수입니다.
public enum VaultCryptoModule {
    public static let filenameEncryption = "standard"
    public static let directoryNameEncryption = true
    public static let filenameEncoding = "base32"
    public static let headerByteCount = 32
    public static let plainChunkByteCount = 65_536
    public static let cipherChunkByteCount = 65_552
    public static let authenticationTagByteCount = 16
    public static let nonceByteCount = 24
    public static let magic: [UInt8] = [0x52, 0x43, 0x4C, 0x4F, 0x4E, 0x45, 0x00, 0x00]
}

/// 파일명 암호화, 이름 비교, 색인 입력 전에 적용하는 Unicode NFC 정규화 경계입니다.
public struct VaultNameNormalizer: Sendable {
    public init() {}

    public func normalizedName(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
    }
}

/// VaultCrypto 오류입니다. 메시지에 비밀번호나 암호화된 이름 같은 민감정보를 담지 않습니다.
public enum VaultCryptoError: Error, Equatable, Sendable, LocalizedError {
    case invalidKeyLength
    case invalidName
    case invalidEncryptedName
    case invalidHeader
    case truncatedCiphertext
    case authenticationFailed
    case invalidChunkSize
    case invalidRange
    case invalidNonceLength
    case invalidObscuredValue
    case invalidRecoveryKit(String)
    case unsupportedRecoveryKitSetting(String)

    public var errorDescription: String? {
        switch self {
        case .invalidKeyLength:
            "암호화 키 길이가 올바르지 않습니다."
        case .invalidName:
            "파일 또는 폴더 이름이 올바르지 않습니다."
        case .invalidEncryptedName:
            "암호화된 이름을 복호화할 수 없습니다. 비밀번호가 다르거나 이름이 손상되었을 수 있습니다."
        case .invalidHeader:
            "암호화 파일 헤더가 올바르지 않습니다."
        case .truncatedCiphertext:
            "암호화 파일이 중간에 잘렸습니다."
        case .authenticationFailed:
            "파일 무결성 검증에 실패했습니다. 비밀번호가 다르거나 파일이 손상되었을 수 있습니다."
        case .invalidChunkSize:
            "암호화 청크 크기가 올바르지 않습니다."
        case .invalidRange:
            "읽으려는 파일 범위가 올바르지 않습니다."
        case .invalidNonceLength:
            "암호화 논스 길이가 올바르지 않습니다."
        case .invalidObscuredValue:
            "가려진 비밀번호 값을 해석할 수 없습니다."
        case let .invalidRecoveryKit(field):
            "복구 키트에서 \(field) 항목을 찾을 수 없습니다."
        case let .unsupportedRecoveryKitSetting(field):
            "복구 키트의 \(field) 설정은 이 앱에서 지원하지 않습니다."
        }
    }
}

/// scrypt로 파생한 rclone crypt 키 묶음입니다.
public struct VaultCryptKeys: Sendable, Equatable {
    public let dataKey: [UInt8]
    public let nameKey: [UInt8]
    public let nameTweak: [UInt8]

    /// rclone 표준 기본 솔트 (`password2`가 빈 값일 때 사용).
    public static let defaultSalt: [UInt8] = [
        0xA8, 0x0D, 0xF4, 0x3A, 0x8F, 0xBD, 0x03, 0x08,
        0xA7, 0xCA, 0xB8, 0x3E, 0x58, 0x1F, 0x86, 0xB1,
    ]

    public init(password: String, password2: String) {
        let salt = password2.isEmpty ? Self.defaultSalt : Array(password2.utf8)
        let derived = Scrypt.derive(password: Array(password.utf8), salt: salt, outputLength: 80)
        dataKey = Array(derived[0 ..< 32])
        nameKey = Array(derived[32 ..< 64])
        nameTweak = Array(derived[64 ..< 80])
    }

    public init(derivedKey: [UInt8]) throws {
        guard derivedKey.count == 80 else { throw VaultCryptoError.invalidKeyLength }
        dataKey = Array(derivedKey[0 ..< 32])
        nameKey = Array(derivedKey[32 ..< 64])
        nameTweak = Array(derivedKey[64 ..< 80])
    }

    public init(dataKey: [UInt8], nameKey: [UInt8], nameTweak: [UInt8]) throws {
        guard dataKey.count == 32, nameKey.count == 32, nameTweak.count == 16 else {
            throw VaultCryptoError.invalidKeyLength
        }
        self.dataKey = dataKey
        self.nameKey = nameKey
        self.nameTweak = nameTweak
    }
}
