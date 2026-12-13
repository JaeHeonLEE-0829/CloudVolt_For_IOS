import Foundation
import VaultCore
#if canImport(Security)
    import Security
#endif

/// Keychain에 저장하는 비밀 값의 키 이름입니다.
/// 값 자체는 절대 로그·오류 메시지에 넣지 않습니다.
public enum KeychainKey {
    /// Google OAuth 토큰 묶음(JSON)입니다.
    public static let googleOAuthTokenSet = "google.oauth.tokenSet"
    /// 사용자가 입력한 Google OAuth Client ID입니다.
    public static let googleOAuthClientID = "google.oauth.clientID"
    /// 보관함 비밀번호(password)입니다.
    public static let vaultPassword = "vault.password"
    /// 보관함 보조 비밀번호(password2)입니다. 빈 문자열도 의미 있는 값입니다.
    public static let vaultPassword2 = "vault.password2"
    /// 데스크톱에서 가져온 경우의 Client Secret입니다.
    public static let googleOAuthClientSecret = "google.oauth.clientSecret"

    /// 모든 키 목록입니다(중복 검사·진단용).
    public static let all: [String] = [
        googleOAuthTokenSet,
        googleOAuthClientID,
        vaultPassword,
        vaultPassword2,
        googleOAuthClientSecret,
    ]
}

/// Keychain 오류입니다. 저장된 값은 담지 않고 상태 코드만 담습니다.
public enum KeychainError: Error, Equatable, Sendable, LocalizedError {
    /// Security 프레임워크가 돌려준 OSStatus입니다.
    case unexpectedStatus(Int32, operation: String)
    /// 저장된 데이터를 문자열로 해석할 수 없습니다.
    case invalidStoredData
    /// 이 플랫폼에서는 Keychain을 사용할 수 없습니다.
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case let .unexpectedStatus(status, operation):
            "Keychain \(operation)에 실패했습니다. (상태: \(status))"
        case .invalidStoredData:
            "Keychain에 저장된 값을 해석할 수 없습니다."
        case .unsupportedPlatform:
            "이 플랫폼에서는 Keychain을 사용할 수 없습니다."
        }
    }
}

/// Security 프레임워크 직접 구현 Keychain 비밀 저장소입니다.
///
/// KeychainAccess를 쓰지 않는 이유는 `VaultAppleAdaptersModule` 주석을
/// 참고하세요. 항목은 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`로
/// 저장해 기기 잠금 해제 후에만, 이 기기에서만 읽을 수 있고 iCloud
/// Keychain으로 동기화되지 않습니다.
public struct KeychainSecretStore: SecretStoring {
    public static let defaultService = VaultAppleAdaptersModule.keychainService

    public let service: String
    /// Keychain Access Group입니다. App Group(`group.local.cloudvault`)과
    /// 다릅니다. Keychain Access Group은 팀 ID 접두사가 붙은 값
    /// (예: `ABCDE12345.local.cloudvault`)이며 entitlement의
    /// `keychain-access-groups`에 선언돼 있어야 합니다. 기본값 nil이면
    /// 앱 기본 그룹을 씁니다. 익스텐션과 공유하려면 실제 팀 ID가 정해진 뒤
    /// 이 값을 명시적으로 넘겨야 합니다.
    public let accessGroup: String?

    public init(
        service: String = KeychainSecretStore.defaultService,
        accessGroup: String? = nil
    ) {
        self.service = service
        self.accessGroup = accessGroup
    }

    // MARK: - SecretStoring

    public func secret(forKey key: String) async throws -> String? {
        try secretValue(forKey: key)
    }

    public func setSecret(_ secret: String?, forKey key: String) async throws {
        // nil은 삭제입니다. 빈 문자열은 의미 있는 값(password2 등)이라 그대로 저장합니다.
        if let secret {
            try setSecretValue(secret, forKey: key)
        } else {
            try deleteSecret(forKey: key)
        }
    }

    // MARK: - 동기 코어

    public func secretValue(forKey key: String) throws -> String? {
        #if canImport(Security)
            var query = baseQuery(forKey: key)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound {
                return nil
            }
            guard status == errSecSuccess else {
                throw KeychainError.unexpectedStatus(status, operation: "조회")
            }
            guard let data = result as? Data,
                  let value = String(data: data, encoding: .utf8)
            else {
                throw KeychainError.invalidStoredData
            }
            return value
        #else
            throw KeychainError.unsupportedPlatform
        #endif
    }

    public func setSecretValue(_ secret: String, forKey key: String) throws {
        #if canImport(Security)
            let data = Data(secret.utf8)
            let attributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let updateStatus = SecItemUpdate(
                baseQuery(forKey: key) as CFDictionary,
                attributes as CFDictionary
            )
            if updateStatus == errSecSuccess {
                return
            }
            guard updateStatus == errSecItemNotFound else {
                throw KeychainError.unexpectedStatus(updateStatus, operation: "저장")
            }
            var addQuery = baseQuery(forKey: key)
            for (name, value) in attributes {
                addQuery[name] = value
            }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecDuplicateItem {
                // 동시 저장 경합 시 한 번 더 갱신을 시도합니다.
                let retryStatus = SecItemUpdate(
                    baseQuery(forKey: key) as CFDictionary,
                    attributes as CFDictionary
                )
                guard retryStatus == errSecSuccess else {
                    throw KeychainError.unexpectedStatus(retryStatus, operation: "저장")
                }
                return
            }
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus, operation: "저장")
            }
        #else
            throw KeychainError.unsupportedPlatform
        #endif
    }

    public func deleteSecret(forKey key: String) throws {
        #if canImport(Security)
            let status = SecItemDelete(baseQuery(forKey: key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainError.unexpectedStatus(status, operation: "삭제")
            }
        #else
            throw KeychainError.unsupportedPlatform
        #endif
    }

    #if canImport(Security)
        private func baseQuery(forKey key: String) -> [String: Any] {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: key,
                // iCloud Keychain 동기화 항목과 섞이지 않게 명시합니다.
                kSecAttrSynchronizable as String: false,
            ]
            if let accessGroup {
                query[kSecAttrAccessGroup as String] = accessGroup
            }
            return query
        }
    #endif
}
