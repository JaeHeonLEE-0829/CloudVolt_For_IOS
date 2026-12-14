// swiftlint:disable cyclomatic_complexity function_body_length
// 복구키트 필드별 분기가 많아 파서 복잡도가 높습니다.
import Foundation

/// 데스크톱 CloudVault `CloudVault-복구키트.txt`와 호환되는 복구 키트입니다.
///
/// `text(createdOn:)`는 데스크톱 원본과 동일한 안내 문구·공백·줄 구성을
/// 생성합니다. 파일로 내보낼 때의 UTF-8 BOM + CRLF 인코딩은 어댑터가 담당하고,
/// `parse(_:)`는 BOM + CRLF 원본도 그대로 읽습니다.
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

    /// 데스크톱 원본과 동일한 복구 키트 텍스트를 생성합니다.
    ///
    /// 비밀번호가 평문으로 들어가므로 보관에 주의해야 합니다.
    /// - Parameter createdOn: 작성일로 기록할 날짜입니다. 기본값은 오늘입니다.
    public func text(createdOn date: Date = Date()) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let createdOn = String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
        // 공백 수까지 데스크톱 원본과 동일하게 유지합니다.
        let lines = [
            "CloudVault 복구 키트",
            "작성일: \(createdOn)",
            "",
            "이 두 값을 잃으면 보관함의 모든 파일을 영구히 열 수 없습니다.",
            "이 파일을 Google Drive 에 올리지 마세요. 비밀번호 관리자나 종이 등 2곳 이상에 보관하세요.",
            "",
            "비밀번호(password)      : \(password)",
            "보조 비밀번호(password2) : \(password2)",
            "",
            "보관함 설정",
            "  저장 위치            : Google Drive 의 \"\(storageLocation)\"",
            "  파일명 암호화        : \(filenameEncryption)",
            "  폴더명 암호화        : \(directoryNameEncryption)",
            "  파일명 인코딩        : \(filenameEncoding)",
            "",
            "이 앱 없이 복구하는 방법 (rclone 만 있으면 됩니다. https://rclone.org)",
            "  1) rclone config create gdrive drive scope=drive",
            "     (브라우저가 열리면 같은 Google 계정으로 로그인)",
            "  2) rclone config create gcrypt crypt remote=\(storageLocation) "
                + "filename_encryption=\(filenameEncryption) "
                + "directory_name_encryption=\(directoryNameEncryption) "
                + "password=\(password) password2=\(password2) --obscure",
            "  3) rclone copy gcrypt: D:\\복구폴더 -P",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    /// 복구 키트 텍스트를 파싱합니다. 알 수 없는 안내 줄은 무시합니다.
    ///
    /// 데스크톱 원본의 UTF-8 BOM과 CRLF 줄바꿈을 허용하며, CRLF의 `\r`가
    /// 값 끝에 섞이지 않도록 줄바꿈 문자까지 함께 다듬습니다.
    public static func parse(_ text: String) throws -> RecoveryKit {
        var password: String?
        var password2: String?
        var storageLocation: String?
        var filenameEncryption: String?
        var directoryNameEncryption: Bool?
        var filenameEncoding: String?

        // "\r\n"은 하나의 문자 클러스터라 "\n" 분리자로 쪼개지지 않으므로 먼저 정규화합니다.
        let withoutBOM = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let normalized = withoutBOM
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let label = String(line[line.startIndex ..< colon])
            let value = String(line[line.index(after: colon)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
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

// swiftlint:enable cyclomatic_complexity function_body_length
