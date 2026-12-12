import Foundation

/// 데스크톱 CloudVault와 바이트 단위로 호환되어야 하는 `rclone crypt` 규격 상수입니다.
/// 실제 암복호화 구현은 M1에서 이 경계 안에 추가합니다.
public enum VaultCryptoModule {
    public static let filenameEncryption = "standard"
    public static let directoryNameEncryption = true
    public static let filenameEncoding = "base32"
    public static let headerByteCount = 32
    public static let plainChunkByteCount = 65_536
    public static let cipherChunkByteCount = 65_552
}

/// 파일명 암호화, 이름 비교, 색인 입력 전에 적용하는 Unicode NFC 정규화 경계입니다.
public struct VaultNameNormalizer: Sendable {
    public init() {}

    public func normalizedName(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
    }
}

public enum VaultCryptoError: Error, Equatable, Sendable {
    case notImplementedYet
}
