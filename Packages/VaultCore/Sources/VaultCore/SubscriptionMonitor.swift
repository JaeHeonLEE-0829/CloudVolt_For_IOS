import Foundation

/// 구독 상태에 대해 사용자에게 보여줄 알림 종류입니다.
public enum SubscriptionAlert: Equatable, Sendable {
    case none
    case endingSoon(daysLeft: Int)
    case ended
    case quotaShrunk
    case overQuota
}

/// 구독 만료일과 저장 용량 상태입니다.
public struct SubscriptionState: Equatable, Sendable {
    public var expiryDate: Date?
    public var totalQuotaBytes: Int64
    public var usedQuotaBytes: Int64
    public var previousTotalQuotaBytes: Int64?

    public init(
        expiryDate: Date?,
        totalQuotaBytes: Int64,
        usedQuotaBytes: Int64,
        previousTotalQuotaBytes: Int64? = nil
    ) {
        self.expiryDate = expiryDate
        self.totalQuotaBytes = totalQuotaBytes
        self.usedQuotaBytes = usedQuotaBytes
        self.previousTotalQuotaBytes = previousTotalQuotaBytes
    }
}

/// 구독 만료·용량 변화를 평가해 알림을 결정합니다.
///
/// 우선순위는 용량 초과 > 만료 > 만료 임박(7일 이내) > 용량 축소 순이며,
/// 사용자가 알림을 미룬(snooze) 동안에는 아무 알림도 띄우지 않습니다.
public struct SubscriptionMonitor: Sendable {
    /// 만료 임박으로 보는 남은 일수 상한입니다.
    public static let endingSoonThresholdDays = 7

    public init() {}

    public func evaluate(
        state: SubscriptionState,
        now: Date,
        snoozedUntil: Date? = nil
    ) -> SubscriptionAlert {
        if let snoozedUntil, snoozedUntil > now {
            return .none
        }
        if state.usedQuotaBytes > state.totalQuotaBytes {
            return .overQuota
        }
        if let expiryDate = state.expiryDate {
            if expiryDate <= now {
                return .ended
            }
            let secondsLeft = expiryDate.timeIntervalSince(now)
            let daysLeft = Int(ceil(secondsLeft / 86_400))
            if daysLeft <= Self.endingSoonThresholdDays {
                return .endingSoon(daysLeft: max(1, daysLeft))
            }
        }
        if let previous = state.previousTotalQuotaBytes, state.totalQuotaBytes < previous {
            return .quotaShrunk
        }
        return .none
    }

    /// 알림을 미룰 때 다시 알려줄 다음 날 아침 9시입니다.
    public func nextMorning(from now: Date, calendar: Calendar = .current) -> Date {
        let startOfToday = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) else {
            return now.addingTimeInterval(86_400)
        }
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }
}
