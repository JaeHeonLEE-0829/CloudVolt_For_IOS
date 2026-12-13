// swiftlint:disable cyclomatic_complexity
// 복구키트 필드별 분기가 많아 파서 복잡도가 높습니다.
import Foundation

/// 데스크톱 CloudVault `CloudVault-복구키트.txt`와 호환되는 복구 키트입니다.
///
/// PRD 2.3에 명시된 핵심 필드 형식을 생성·파싱합니다. 데스크톱 전체 텍스트의
/// 안내 문구까지는 PRD에 없어, 핵심 필드 왕복 호환을 보장하는 형식으로 생성합니다.
public struct RecoveryKit: Sendable, Equatable {
    public var password: String
    public var password2: String
    public var storageLocation: String
    public var filenameEncryption: String
    public var directoryNameEncryption: Bool
    public var filenameEncoding: String

    public init(
        password: String,
        password2: String,
        storageLocation: String = "gdrive:vault",
        filenameEncryption: String = "standard",
        directoryNameEncryption: Bool = true,
        filenameEncoding: String = "base32"
    ) {
        self.password = password
        self.password2 = password2
        self.storageLocation = storageLocation
        self.filenameEncryption = filenameEncryption
        self.directoryNameEncryption = directoryNameEncryption
        self.filenameEncoding = filenameEncoding
    }

    /// 이 키트로 VaultCrypt 코어를 만듭니다.
    public func makeCrypt() -> VaultCrypt {
        VaultCrypt(password: password, password2: password2)
    }

    /// 복구 키트 텍스트를 생성합니다. 비밀번호가 평문으로 들어가므로 보관에 주의해야 합니다.
    public func text() -> String {
        """
        CloudVault 복구 키트

        비밀번호(password)      : \(password)
        보조 비밀번호(password2) : \(password2)
        저장 위치            : Google Drive 의 "\(storageLocation)"
        파일명 암호화        : \(filenameEncryption)
        폴더명 암호화        : \(directoryNameEncryption)
        파일명 인코딩        : \(filenameEncoding)
        """
    }

    /// 복구 키트 텍스트를 파싱합니다. 알 수 없는 안내 줄은 무시합니다.
    public static func parse(_ text: String) throws -> RecoveryKit {
        var password: String?
        var password2: String?
        var storageLocation: String?
        var filenameEncryption: String?
        var directoryNameEncryption: Bool?
        var filenameEncoding: String?

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let label = String(line[line.startIndex ..< colon])
            let value = String(line[line.index(after: colon)...])
                .trimmingCharacters(in: .whitespaces)
            if label.contains("password2") || label.contains("보조 비밀번호") {
                password2 = value
            } else if label.contains("password") || label.contains("비밀번호") {
                password = value
            } else if label.contains("저장 위치") {
                storageLocation = extractQuoted(value) ?? value
            } else if label.contains("파일명 암호화") {
                filenameEncryption = value
            } else if label.contains("폴더명 암호화") {
                directoryNameEncryption = value.lowercased() == "true"
            } else if label.contains("파일명 인코딩") {
                filenameEncoding = value
            }
        }

        guard let password, !password.isEmpty else {
            throw VaultCryptoError.invalidRecoveryKit("비밀번호(password)")
        }
        guard let password2 else {
            throw VaultCryptoError.invalidRecoveryKit("보조 비밀번호(password2)")
        }
        let kit = RecoveryKit(
            password: password,
            password2: password2,
            storageLocation: storageLocation ?? "gdrive:vault",
            filenameEncryption: filenameEncryption ?? "standard",
            directoryNameEncryption: directoryNameEncryption ?? true,
            filenameEncoding: filenameEncoding ?? "base32"
        )
        guard kit.filenameEncryption == "standard" else {
            throw VaultCryptoError.unsupportedRecoveryKitSetting("파일명 암호화")
        }
        guard kit.directoryNameEncryption else {
            throw VaultCryptoError.unsupportedRecoveryKitSetting("폴더명 암호화")
        }
        guard kit.filenameEncoding == "base32" else {
            throw VaultCryptoError.unsupportedRecoveryKitSetting("파일명 인코딩")
        }
        return kit
    }

    private static func extractQuoted(_ value: String) -> String? {
        guard let first = value.firstIndex(of: "\""),
              let last = value.lastIndex(of: "\""),
              first < last else { return nil }
        return String(value[value.index(after: first) ..< last])
    }
}

// swiftlint:enable cyclomatic_complexity
