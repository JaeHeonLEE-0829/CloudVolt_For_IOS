import DriveClient
import Foundation

/// 앱이 제대로 켜지지 못하고 연달아 꺼지는지 봅니다.
///
/// 켜질 때마다 시각을 적고, 한동안 잘 돌거나 뒤로 가면 지웁니다. 지우지 못하고 남은 시각이
/// 짧은 사이에 쌓였으면 켜자마자 꺼지고 있는 것입니다.
public enum LaunchGuard {
    /// 이 시간(초) 안의 시작만 셉니다.
    public static let window: TimeInterval = 600
    /// 이만큼 연달아 실패하면 안전 모드로 켭니다.
    public static let failureLimit = 3
    /// 이 시간(초) 동안 돌면 잘 켜진 것으로 봅니다.
    public static let stableSeconds: TimeInterval = 30

    /// 이번 시작을 더한 기록입니다. 오래된 것과 시계를 돌려 미래가 된 것은 뺍니다.
    public static func recording(_ now: TimeInterval, after starts: [TimeInterval]) -> [TimeInterval] {
        starts.filter { $0 <= now && now - $0 < window } + [now]
    }

    /// `starts`의 마지막은 이번 시작이라 실패로 세지 않습니다.
    public static func needsSafeMode(_ starts: [TimeInterval]) -> Bool {
        starts.count > failureLimit
    }
}

/// 기기에 저장한 상태를 읽은 결과입니다.
public struct HealedState<Value> {
    public var value: Value?
    /// 저장된 내용이 깨져 있었는지입니다.
    public var wasDamaged: Bool

    public init(value: Value? = nil, wasDamaged: Bool = false) {
        self.value = value
        self.wasDamaged = wasDamaged
    }
}

/// 저장된 상태를 읽고, 깨졌으면 마지막으로 잘 읽힌 사본에서 되살립니다.
///
/// 깨진 내용은 지우지 않고 `keepDamaged`에 넘겨 원인을 찾을 수 있게 합니다.
public func loadHealing<Value: Decodable>(
    _ type: Value.Type,
    current: Data?,
    backup: Data?,
    saveBackup: (Data) -> Void,
    keepDamaged: (Data) -> Void
) -> HealedState<Value> {
    guard let current else {
        return HealedState()
    }
    if let value = try? JSONDecoder().decode(type, from: current) {
        if current != backup {
            saveBackup(current)
        }
        return HealedState(value: value)
    }
    keepDamaged(current)
    return HealedState(
        value: backup.flatMap { try? JSONDecoder().decode(type, from: $0) },
        wasDamaged: true
    )
}

/// 사용자가 할 일 없이 다시 하면 풀릴 수 있는 오류인지입니다(연결 끊김, Google 쪽 일시 문제).
public func isTemporaryFailure(_ error: any Error) -> Bool {
    (error as? DriveError)?.isRetryable == true
}
