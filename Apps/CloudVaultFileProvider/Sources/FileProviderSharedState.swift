// swiftlint:disable opening_brace nesting
import DriveClient
import Foundation
import Security
import VaultCore
import VaultCrypto

/// 메인 앱이 App Group에 게시한 인증 상태입니다.
///
/// JSON 형식은 메인 앱(`AppExtensionIntegration`)과 공유하는 계약입니다.
/// 비밀값은 담지 않습니다. 토큰·보관함 비밀번호는 메인 앱이
/// App Group 이름으로 둔 Keychain 사본에서 읽습니다.
struct FileProviderAuthState: Decodable {
    var isAuthenticated: Bool
    var vaultFolderName: String?
    var updatedAt: Date?
}

/// 메인 앱이 익스텐션용으로 둔 Keychain 사본의 조회 경계입니다.
///
/// 서비스 이름은 메인 앱 `AppExtensionIntegration`, 키 이름은
/// `KeychainKey`와 같은 값을 써야 합니다. 익스텐션은 Tier 1 모듈만
/// 링크하므로 어댑터를 가져오지 않고 Security 프레임워크로 직접 읽습니다.
enum FileProviderKeychain {
    static let service = "local.cloudvault.extension"
    static let tokenSetKey = "google.oauth.tokenSet"
    static let clientIDKey = "google.oauth.clientID"
    static let clientSecretKey = "google.oauth.clientSecret"
    static let vaultPasswordKey = "vault.password"
    static let vaultPassword2Key = "vault.password2"

    static func secret(forKey key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: false,
            kSecAttrAccessGroup as String: AppGroup.identifier,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// 갱신된 토큰 묶음을 같은 항목에 다시 저장합니다(실패해도 무시).
    /// 그사이 로그아웃해 지워진 항목은 되살리지 않도록 새로 만들지 않습니다.
    static func saveSecret(_ value: String, forKey key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: false,
            kSecAttrAccessGroup as String: AppGroup.identifier,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        _ = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }
}

/// Keychain에 저장된 OAuth 토큰 묶음입니다.
/// 형식은 메인 앱 어댑터 `OAuthTokenSet`의 JSON 인코딩과 같습니다.
struct StoredOAuthTokenSet: Codable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var scope: String?
    var tokenType: String

    func isExpired(now: Date = Date(), leeway: TimeInterval = 120) -> Bool {
        expiresAt <= now.addingTimeInterval(leeway)
    }
}

/// 익스텐션용 액세스 토큰 공급자입니다.
///
/// 만료가 임박하면 Refresh Token으로 갱신하고, 갱신 결과를
/// Keychain 사본에만 다시 저장합니다(메인 앱은 자기 토큰을 따로 갱신합니다). 토큰 값은
/// 로그·오류 메시지에 넣지 않습니다.
actor FileProviderTokenProvider: DriveAccessTokenProviding {
    private var tokenSet: StoredOAuthTokenSet
    private let clientID: String
    private let clientSecret: String?
    private var inFlightRefresh: Task<StoredOAuthTokenSet, Error>?

    init(tokenSet: StoredOAuthTokenSet, clientID: String, clientSecret: String?) {
        self.tokenSet = tokenSet
        self.clientID = clientID
        self.clientSecret = clientSecret
    }

    func accessToken() async throws -> String {
        if !tokenSet.isExpired() {
            return tokenSet.accessToken
        }
        if let inFlightRefresh {
            return try await inFlightRefresh.value.accessToken
        }
        let current = tokenSet
        let clientID = clientID
        let clientSecret = clientSecret
        let task = Task {
            try await Self.refresh(
                current: current,
                clientID: clientID,
                clientSecret: clientSecret
            )
        }
        inFlightRefresh = task
        do {
            let refreshed = try await task.value
            inFlightRefresh = nil
            tokenSet = refreshed
            if let data = try? JSONEncoder().encode(refreshed),
               let stored = String(data: data, encoding: .utf8)
            {
                FileProviderKeychain.saveSecret(stored, forKey: FileProviderKeychain.tokenSetKey)
            }
            return refreshed.accessToken
        } catch {
            inFlightRefresh = nil
            throw error
        }
    }

    private struct TokenResponse: Decodable {
        var accessToken: String
        var expiresIn: Int
        var refreshToken: String?
        var scope: String?
        var tokenType: String

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresIn = "expires_in"
            case refreshToken = "refresh_token"
            case scope
            case tokenType = "token_type"
        }
    }

    private static func refresh(
        current: StoredOAuthTokenSet,
        clientID: String,
        clientSecret: String?
    ) async throws -> StoredOAuthTokenSet {
        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
            throw FileProviderTokenError.missingRefreshToken
        }
        var parameters: [(String, String)] = [
            ("client_id", clientID),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
        ]
        if let clientSecret, !clientSecret.isEmpty {
            parameters.append(("client_secret", clientSecret))
        }
        // 토큰 엔드포인트 URL은 상수라 항상 유효합니다.
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = formEncodedBody(parameters: parameters)
        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200 ..< 300).contains(statusCode),
              let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data)
        else {
            throw FileProviderTokenError.refreshFailed
        }
        return StoredOAuthTokenSet(
            accessToken: decoded.accessToken,
            refreshToken: decoded.refreshToken ?? refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(decoded.expiresIn)),
            scope: decoded.scope ?? current.scope,
            tokenType: decoded.tokenType
        )
    }

    private static func formEncodedBody(parameters: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = parameters.map { name, value in
            let encodedName = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedName)=\(encodedValue)"
        }
        return Data(encoded.joined(separator: "&").utf8)
    }
}

/// 토큰 갱신 오류입니다. 토큰 값은 담지 않습니다.
enum FileProviderTokenError: Error, LocalizedError {
    case missingRefreshToken
    case refreshFailed

    var errorDescription: String? {
        switch self {
        case .missingRefreshToken, .refreshFailed:
            "로그인이 만료됐어요. CloudVault 앱에서 다시 로그인해 주세요."
        }
    }
}

/// 인증 상태를 확인해 실제 제공자를 만드는 팩토리입니다.
///
/// 다음 조건을 모두 만족할 때만 제공자를 돌려줍니다.
/// 하나라도 어긋나면 `nil`이라 모든 요청이 `notAuthenticated`가 됩니다.
/// - 메인 앱이 게시한 인증 상태가 `isAuthenticated == true`
/// - Keychain 사본에 토큰 묶음·Client ID·보관함 비밀번호가 있음
///
/// 제공자는 인증 상태 지문이 바뀔 때만 새로 만듭니다(키 파생 비용 절약).
/// 로그아웃으로 상태가 바뀌면 캐시가 비워져 즉시 거절로 돌아갑니다.
enum FileProviderProviderFactory {
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var fingerprint: String?
        private var provider: VaultDriveFileProvider?

        func cachedProvider(forFingerprint fingerprint: String) -> VaultDriveFileProvider? {
            lock.withLock {
                self.fingerprint == fingerprint ? provider : nil
            }
        }

        func store(provider: VaultDriveFileProvider, fingerprint: String) {
            lock.withLock {
                self.provider = provider
                self.fingerprint = fingerprint
            }
        }

        func clear() {
            lock.withLock {
                provider = nil
                fingerprint = nil
            }
        }
    }

    private static let cache = Cache()

    static func makeProvider() -> VaultDriveFileProvider? {
        guard let stateData = authStateData(),
              let state = try? JSONDecoder().decode(FileProviderAuthState.self, from: stateData),
              state.isAuthenticated,
              let tokenSet = storedTokenSet(),
              let clientID = FileProviderKeychain.secret(forKey: FileProviderKeychain.clientIDKey),
              !clientID.isEmpty,
              let password = FileProviderKeychain.secret(forKey: FileProviderKeychain.vaultPasswordKey),
              !password.isEmpty
        else {
            cache.clear()
            return nil
        }
        let password2 = FileProviderKeychain.secret(
            forKey: FileProviderKeychain.vaultPassword2Key
        ) ?? ""
        let fingerprint = SHA256Digest.hexDigest(
            of: stateData + Data(clientID.utf8) + Data(password.utf8) + Data(password2.utf8)
        )
        if let cached = cache.cachedProvider(forFingerprint: fingerprint) {
            return cached
        }
        let vaultFolderName = state.vaultFolderName?.isEmpty == false
            ? state.vaultFolderName ?? VaultCoreModule.defaultVaultFolderName
            : VaultCoreModule.defaultVaultFolderName
        let tokenProvider = FileProviderTokenProvider(
            tokenSet: tokenSet,
            clientID: clientID,
            clientSecret: FileProviderKeychain.secret(
                forKey: FileProviderKeychain.clientSecretKey
            )
        )
        let provider = VaultDriveFileProvider(
            drive: DriveClient(
                configuration: DriveClientConfiguration(vaultFolderName: vaultFolderName),
                tokenProvider: tokenProvider
            ),
            crypt: VaultCrypt(password: password, password2: password2),
            vaultFolderName: vaultFolderName,
            hiddenIDs: { PublishedHiddenItems.load(from: AppGroup.containerURL).ids }
        )
        cache.store(provider: provider, fingerprint: fingerprint)
        return provider
    }

    private static func authStateData() -> Data? {
        // SideStore가 바꾼 그룹 이름도 찾도록 메인 앱과 같은 공용 폴더를 씁니다.
        guard let containerURL = AppGroup.containerURL else {
            return nil
        }
        let stateURL = containerURL
            .appendingPathComponent("SharedState", isDirectory: true)
            .appendingPathComponent("auth-state.json")
        return try? Data(contentsOf: stateURL)
    }

    private static func storedTokenSet() -> StoredOAuthTokenSet? {
        guard let stored = FileProviderKeychain.secret(forKey: FileProviderKeychain.tokenSetKey),
              let data = stored.data(using: .utf8)
        else {
            return nil
        }
        return try? JSONDecoder().decode(StoredOAuthTokenSet.self, from: data)
    }
}

// swiftlint:enable opening_brace nesting
