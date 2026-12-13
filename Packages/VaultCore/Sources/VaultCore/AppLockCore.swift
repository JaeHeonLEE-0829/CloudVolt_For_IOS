import Foundation

/// 앱을 백그라운드로 보낸 뒤 자동 잠금까지의 간격입니다.
public enum AutoLockInterval: Int, Codable, Sendable, CaseIterable {
    case immediate = 0
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900

    public var koreanLabel: String {
        switch self {
        case .immediate:
            "즉시"
        case .oneMinute:
            "1분"
        case .fiveMinutes:
            "5분"
        case .fifteenMinutes:
            "15분"
        }
    }
}

/// 앱 잠금 상태 머신입니다. 생체 인증 자체는 어댑터가 수행하고,
/// 여기서는 잠금 여부 전이만 결정합니다.
public struct AppLockStateMachine: Equatable, Sendable {
    public var isEnabled: Bool
    public var interval: AutoLockInterval
    public private(set) var isLocked: Bool
    private var backgroundedAt: Date?

    public init(isEnabled: Bool, interval: AutoLockInterval) {
        self.isEnabled = isEnabled
        self.interval = interval
        // 잠금이 켜져 있으면 앱 시작 시점부터 잠긴 상태입니다.
        isLocked = isEnabled
        backgroundedAt = nil
    }

    /// 백그라운드 진입을 기록합니다. 즉시 잠금이면 바로 잠급니다.
    public mutating func appDidEnterBackground(now: Date) {
        guard isEnabled else {
            return
        }
        backgroundedAt = now
        if interval == .immediate {
            isLocked = true
        }
    }

    /// 포그라운드 복귀 시 잠금 여부를 확정하고, 인증이 필요한지 반환합니다.
    @discardableResult
    public mutating func appWillEnterForeground(now: Date) -> Bool {
        guard isEnabled else {
            isLocked = false
            backgroundedAt = nil
            return false
        }
        if let backgroundedAt, now.timeIntervalSince(backgroundedAt) >= TimeInterval(interval.rawValue) {
            isLocked = true
        }
        backgroundedAt = nil
        return isLocked
    }

    /// 인증에 성공해 잠금을 풉니다.
    public mutating func unlock() {
        isLocked = false
        backgroundedAt = nil
    }

    /// 설정 화면 등에서 즉시 잠급니다. 잠금이 꺼져 있으면 아무 일도 하지 않습니다.
    public mutating func lockNow() {
        guard isEnabled else {
            return
        }
        isLocked = true
    }
}

/// Face ID/Touch ID 같은 생체 인증 어댑터가 구현하는 프로토콜입니다.
public protocol BiometricAuthenticating: Sendable {
    /// 사용자에게 `reason`을 보여주고 인증 성공 여부를 반환합니다.
    func authenticate(reason: String) async throws -> Bool
}
