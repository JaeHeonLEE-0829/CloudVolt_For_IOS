import Foundation

/// Google OAuth 토큰 묶음입니다. Keychain에만 저장하고 로그에 남기지 않습니다.
public struct OAuthTokenSet: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var scope: String?
    public var tokenType: String

    public init(
        accessToken: String,
        refreshToken: String?,
        expiresAt: Date,
        scope: String?,
        tokenType: String = "Bearer"
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
        self.tokenType = tokenType
    }

    /// 만료 여부입니다. `leeway`만큼 일찍 만료된 것으로 취급해
    /// 요청 도중 만료되는 상황을 피합니다.
    public func isExpired(now: Date = Date(), leeway: TimeInterval = 60) -> Bool {
        expiresAt <= now.addingTimeInterval(leeway)
    }

    /// 만료까지 남은 초입니다. 이미 지났으면 음수입니다.
    public func remainingLifetime(now: Date = Date()) -> TimeInterval {
        expiresAt.timeIntervalSince(now)
    }
}
