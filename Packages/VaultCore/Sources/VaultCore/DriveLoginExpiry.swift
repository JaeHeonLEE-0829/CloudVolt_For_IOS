import Foundation

/// Google Drive 로그인(토큰) 만료 상태입니다. PRD 2.4의
/// `none | expires | expired | unknown` 추적과 대응합니다.
public enum DriveLoginExpiryState: Equatable, Sendable {
    /// 저장된 로그인 토큰이 없습니다.
    case none
    /// 토큰이 있으며 지정한 시각에 만료될 예정입니다.
    case expires(at: Date)
    /// 토큰이 만료됐거나 `invalid_grant`로 무효화됐습니다. 재로그인이 필요합니다.
    case expired
    /// 토큰은 있지만 만료 시각을 알 수 없습니다.
    case unknown

    public var koreanTitle: String {
        switch self {
        case .none:
            "로그인 정보 없음"
        case .expires:
            "만료 예정"
        case .expired:
            "로그인 만료"
        case .unknown:
            "만료 정보 알 수 없음"
        }
    }

    /// 만료 7일 이내이거나 이미 만료됐으면 경고가 필요합니다.
    public func shouldWarn(now: Date) -> Bool {
        switch self {
        case .expired:
            true
        case let .expires(at):
            at.timeIntervalSince(now) <= 7 * 24 * 60 * 60
        case .none, .unknown:
            false
        }
    }

    /// 만료까지 남은 일수입니다. 만료 예정 상태가 아니면 `nil`입니다.
    public func daysRemaining(now: Date) -> Int? {
        guard case let .expires(at) = self else {
            return nil
        }
        let seconds = at.timeIntervalSince(now)
        guard seconds > 0 else {
            return 0
        }
        return Int(seconds / (24 * 60 * 60))
    }
}

/// 토큰 보유 상태로부터 로그인 만료 상태를 판정합니다.
public struct DriveLoginExpiryEvaluator: Sendable {
    public init() {}

    public func evaluate(
        hasRefreshToken: Bool,
        refreshTokenExpiresAt: Date?,
        accessTokenExpiresAt: Date?,
        invalidGrant: Bool,
        now: Date
    ) -> DriveLoginExpiryState {
        if invalidGrant {
            return .expired
        }
        if hasRefreshToken {
            guard let refreshTokenExpiresAt else {
                return .unknown
            }
            return refreshTokenExpiresAt <= now ? .expired : .expires(at: refreshTokenExpiresAt)
        }
        guard let accessTokenExpiresAt else {
            return .none
        }
        return accessTokenExpiresAt <= now ? .expired : .expires(at: accessTokenExpiresAt)
    }
}
