import DriveClient
import Foundation
import VaultCore

/// Keychain에 저장된 OAuth 토큰을 공급하고, 만료가 임박하면 갱신합니다.
///
/// `DriveAccessTokenProviding` 구현체라 `DriveClient`가 그대로 사용할 수
/// 있습니다. actor라 동시 호출에서도 갱신이 한 번만 일어납니다.
public actor KeychainOAuthTokenStore: DriveAccessTokenProviding {
    /// 만료된 토큰 묶음을 받아 새 묶음을 돌려주는 갱신 클로저입니다.
    public typealias RefreshHandler = @Sendable (OAuthTokenSet) async throws -> OAuthTokenSet

    private let secretStore: any SecretStoring
    private let key: String
    private let refreshHandler: RefreshHandler?
    private let expiryLeeway: TimeInterval
    private let now: @Sendable () -> Date
    private var cachedTokenSet: OAuthTokenSet?
    private var inFlightRefresh: Task<OAuthTokenSet, Error>?

    public init(
        secretStore: any SecretStoring = KeychainSecretStore(),
        key: String = KeychainKey.googleOAuthTokenSet,
        refreshHandler: RefreshHandler? = nil,
        expiryLeeway: TimeInterval = 120,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.secretStore = secretStore
        self.key = key
        self.refreshHandler = refreshHandler
        self.expiryLeeway = expiryLeeway
        self.now = now
    }

    /// Google 설정으로 갱신 클로저까지 연결한 편의 이니셜라이저입니다.
    public init(
        configuration: GoogleOAuthConfiguration,
        secretStore: any SecretStoring = KeychainSecretStore(),
        key: String = KeychainKey.googleOAuthTokenSet,
        tokenClient: GoogleOAuthTokenClient? = nil,
        expiryLeeway: TimeInterval = 120,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let client = tokenClient ?? GoogleOAuthTokenClient(configuration: configuration)
        self.secretStore = secretStore
        self.key = key
        refreshHandler = { current in try await client.refresh(current) }
        self.expiryLeeway = expiryLeeway
        self.now = now
    }

    /// 저장된 토큰 묶음입니다. 없으면 nil입니다.
    public func storedTokenSet() async throws -> OAuthTokenSet? {
        if let cachedTokenSet {
            return cachedTokenSet
        }
        guard let stored = try await secretStore.secret(forKey: key) else {
            return nil
        }
        guard let data = stored.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(OAuthTokenSet.self, from: data)
        else {
            throw GoogleOAuthError.invalidStoredToken
        }
        cachedTokenSet = decoded
        return decoded
    }

    /// 토큰 묶음을 저장합니다(로그인 성공·갱신 성공 시).
    public func save(_ tokenSet: OAuthTokenSet) async throws {
        let data = try JSONEncoder().encode(tokenSet)
        guard let stored = String(data: data, encoding: .utf8) else {
            throw GoogleOAuthError.invalidStoredToken
        }
        try await secretStore.setSecret(stored, forKey: key)
        cachedTokenSet = tokenSet
    }

    /// 저장된 토큰을 지웁니다(로그아웃·연결 해제 시).
    public func clear() async throws {
        try await secretStore.setSecret(nil, forKey: key)
        cachedTokenSet = nil
    }

    /// 유효한 토큰 묶음입니다. 만료가 임박하면 갱신 후 저장해 돌려줍니다.
    public func validTokenSet() async throws -> OAuthTokenSet {
        guard let current = try await storedTokenSet() else {
            throw GoogleOAuthError.noStoredToken
        }
        if !current.isExpired(now: now(), leeway: expiryLeeway) {
            return current
        }
        guard let refreshHandler else {
            throw GoogleOAuthError.missingRefreshToken
        }
        // 동시 호출이 겹쳐도 갱신 요청은 한 번만 보냅니다.
        if let inFlightRefresh {
            return try await inFlightRefresh.value
        }
        let task = Task { try await refreshHandler(current) }
        inFlightRefresh = task
        do {
            let refreshed = try await task.value
            inFlightRefresh = nil
            try await save(refreshed)
            return refreshed
        } catch {
            inFlightRefresh = nil
            throw error
        }
    }

    // MARK: - DriveAccessTokenProviding

    /// 토큰을 갱신하다 생긴 일시 오류는 `DriveError`로 바꿔, Drive 요청처럼 자동으로 다시 시도하게 합니다.
    public func accessToken() async throws -> String {
        do {
            return try await validTokenSet().accessToken
        } catch let error as GoogleOAuthError {
            throw Self.requestError(for: error)
        }
    }

    private static func requestError(for error: GoogleOAuthError) -> any Error {
        switch error {
        case let .networkFailed(code):
            let offline: [URLError.Code] = [
                .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
            ]
            return offline.contains(URLError.Code(rawValue: code))
                ? DriveError.networkUnavailable
                : DriveError.connectionInterrupted
        case let .tokenRequestFailed(statusCode, _) where statusCode >= 500:
            return DriveError.serverError(statusCode: statusCode, retryAfterSeconds: nil)
        case let .tokenRequestFailed(_, errorCode) where errorCode == "invalid_grant":
            return DriveError.unauthorized
        default:
            return error
        }
    }
}
