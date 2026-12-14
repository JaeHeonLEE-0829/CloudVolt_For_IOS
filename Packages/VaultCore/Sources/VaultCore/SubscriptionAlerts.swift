import DriveClient
import Foundation

/// 구독 알림 종류의 영속화·식별자용 표현입니다.
public enum SubscriptionAlertKind: String, Codable, CaseIterable, Sendable {
    case none
    case endingSoon = "ending-soon"
    case ended
    case quotaShrunk = "quota-shrunk"
    case overQuota = "over-quota"

    /// 심각도입니다. 스누즈 중 더 심각한 상태로 전이하면 즉시 알립니다.
    public var severity: Int {
        switch self {
        case .none:
            0
        case .quotaShrunk:
            1
        case .endingSoon:
            2
        case .ended:
            3
        case .overQuota:
            4
        }
    }

    public var koreanTitle: String {
        switch self {
        case .none:
            "구독 상태가 정상이에요"
        case .endingSoon:
            "구독이 곧 끝나요"
        case .ended:
            "구독이 끝났어요"
        case .quotaShrunk:
            "저장 용량이 줄었어요"
        case .overQuota:
            "저장 용량을 초과했어요"
        }
    }
}

public extension SubscriptionAlert {
    var kind: SubscriptionAlertKind {
        switch self {
        case .none:
            .none
        case .endingSoon:
            .endingSoon
        case .ended:
            .ended
        case .quotaShrunk:
            .quotaShrunk
        case .overQuota:
            .overQuota
        }
    }

    /// 같은 알림을 중복 발송하지 않기 위한 지문입니다.
    ///
    /// 만료 임박은 남은 일수가 바뀔 때마다 지문이 달라져 하루에 한 번씩
    /// 다시 알립니다(7일 전부터 종료일까지 카운트다운).
    var fingerprint: String {
        switch self {
        case let .endingSoon(daysLeft):
            "\(kind.rawValue):\(daysLeft)"
        default:
            kind.rawValue
        }
    }

    var koreanTitle: String {
        kind.koreanTitle
    }

    /// 알림·화면에 함께 쓰는 한국어 설명입니다.
    var koreanMessage: String {
        switch self {
        case .none:
            "지금은 알려드릴 구독 문제가 없어요."
        case let .endingSoon(daysLeft):
            "종료일까지 \(daysLeft)일 남았어요. 보관함 전체를 복호화해 "
                + "로컬이나 외장 저장소에 백업해 두는 것을 권해요."
        case .ended:
            "구독이 종료됐어요. 파일이 지워지기 전에 전체 복호화 백업을 실행해 주세요."
        case .quotaShrunk:
            "전체 저장 용량이 이전보다 줄었어요. 사용량이 새 용량을 넘지 않는지 확인해 주세요."
        case .overQuota:
            "사용량이 저장 용량을 초과했어요. 업로드가 막힐 수 있으니 전체 복호화 백업을 권해요."
        }
    }

    /// 지문에서 알림을 복원합니다. 스누즈된 알림을 다시 띄울 때 씁니다.
    init?(fingerprint: String) {
        let parts = fingerprint.split(separator: ":", maxSplits: 1).map(String.init)
        guard let kind = SubscriptionAlertKind(rawValue: parts.first ?? "") else {
            return nil
        }
        switch kind {
        case .none:
            self = .none
        case .endingSoon:
            let daysLeft = parts.count > 1 ? Int(parts[1]) ?? 7 : 7
            self = .endingSoon(daysLeft: max(1, daysLeft))
        case .ended:
            self = .ended
        case .quotaShrunk:
            self = .quotaShrunk
        case .overQuota:
            self = .overQuota
        }
    }
}

/// 로컬 알림 하나를 예약하라는 요청입니다. Apple 프레임워크에 의존하지 않습니다.
public struct SubscriptionNotificationRequest: Codable, Equatable, Identifiable, Sendable {
    /// 모든 구독 알림 식별자의 접두사입니다. 교체·취소 시 이 접두사로 찾습니다.
    public static let identifierPrefix = "local.cloudvault.subscription."
    /// 알림 카테고리 식별자입니다. "내일 다시 알림" 액션이 붙습니다.
    public static let categoryIdentifier = "local.cloudvault.subscription"
    /// "내일 다시 알림" 액션 식별자입니다.
    public static let snoozeActionIdentifier = "local.cloudvault.subscription.snooze-tomorrow"

    public var id: String
    public var kind: SubscriptionAlertKind
    public var title: String
    public var body: String
    /// 발송 시각입니다. `nil`이면 즉시 발송합니다.
    public var fireDate: Date?

    public init(
        id: String,
        kind: SubscriptionAlertKind,
        title: String,
        body: String,
        fireDate: Date?
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.fireDate = fireDate
    }

    public init(alert: SubscriptionAlert, fireDate: Date?) {
        self.init(
            id: Self.identifierPrefix + alert.fingerprint,
            kind: alert.kind,
            title: alert.koreanTitle,
            body: alert.koreanMessage,
            fireDate: fireDate
        )
    }

    public var isImmediate: Bool {
        fireDate == nil
    }
}

/// 구독 알림의 영속 상태입니다. App Group 컨테이너에 JSON으로 저장합니다.
///
/// 용량 기준값(`lastSeenTotalQuotaBytes`)을 함께 보관하므로, 호출자가 이전
/// 용량을 넘기지 않아도 용량 축소 전이를 감지할 수 있습니다. 축소를 한 번
/// 알린 뒤에는 기준값이 새 용량으로 갱신돼 같은 축소를 반복 알리지 않습니다.
public struct SubscriptionAlertRecord: Codable, Equatable, Sendable {
    public var lastNotifiedFingerprint: String?
    public var lastNotifiedAt: Date?
    /// "내일 다시 알림"으로 미룬 시각입니다.
    public var snoozedUntil: Date?
    /// 미뤄 둔 알림의 지문입니다. 상태가 해소돼도 약속한 재알림은 지킵니다.
    public var snoozedFingerprint: String?
    public var lastSeenTotalQuotaBytes: Int64?
    public var expiryDate: Date?
    public var updatedAt: Date

    public init(
        lastNotifiedFingerprint: String? = nil,
        lastNotifiedAt: Date? = nil,
        snoozedUntil: Date? = nil,
        snoozedFingerprint: String? = nil,
        lastSeenTotalQuotaBytes: Int64? = nil,
        expiryDate: Date? = nil,
        updatedAt: Date = Date(timeIntervalSince1970: 0)
    ) {
        self.lastNotifiedFingerprint = lastNotifiedFingerprint
        self.lastNotifiedAt = lastNotifiedAt
        self.snoozedUntil = snoozedUntil
        self.snoozedFingerprint = snoozedFingerprint
        self.lastSeenTotalQuotaBytes = lastSeenTotalQuotaBytes
        self.expiryDate = expiryDate
        self.updatedAt = updatedAt
    }

    /// 미뤄 둔 알림입니다. 없으면 `nil`입니다.
    public var snoozedAlert: SubscriptionAlert? {
        snoozedFingerprint.flatMap(SubscriptionAlert.init(fingerprint:))
    }
}

/// 구독 알림 영속 상태 저장 경계입니다.
public protocol SubscriptionAlertRecordStoring: Sendable {
    func loadRecord() async throws -> SubscriptionAlertRecord?
    func saveRecord(_ record: SubscriptionAlertRecord) async throws
    func clearRecord() async throws
}

public extension SubscriptionAlertRecordStoring {
    /// 사용자가 입력한 Google One 종료일을 기록에 저장합니다.
    ///
    /// Google One 종료일은 Drive API가 알려 주지 않아 사용자가 직접
    /// 입력합니다. `nil`이면 종료일을 지웁니다. 알림 지문·스누즈·용량
    /// 기준값 등 나머지 기록은 그대로 보존하고, 날짜는 해당 날 0시로
    /// 정규화해 저장합니다. 저장된 기록을 돌려줍니다.
    @discardableResult
    func saveExpiryDate(
        _ expiryDate: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async throws -> SubscriptionAlertRecord {
        var record = try await loadRecord() ?? SubscriptionAlertRecord()
        record.expiryDate = expiryDate.map { calendar.startOfDay(for: $0) }
        record.updatedAt = now
        try await saveRecord(record)
        return record
    }
}

/// JSON 파일 기반 구독 알림 상태 저장소입니다.
public struct FileSubscriptionAlertRecordStore: SubscriptionAlertRecordStoring {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// App Group 컨테이너 등 기준 디렉터리 아래 기본 위치입니다.
    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("subscription-alert-record.json")
    }

    public func loadRecord() async throws -> SubscriptionAlertRecord? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        // 손상된 기록 때문에 알림 자체가 막히지 않도록, 읽지 못하면
        // 처음 상태로 취급합니다(최악의 경우 알림이 한 번 더 갑니다).
        return try? JSONDecoder().decode(SubscriptionAlertRecord.self, from: data)
    }

    public func saveRecord(_ record: SubscriptionAlertRecord) async throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(record).write(to: fileURL, options: [.atomic])
    }

    public func clearRecord() async throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}

/// 메모리 기반 구독 알림 상태 저장소입니다. 테스트·미리보기용입니다.
public actor InMemorySubscriptionAlertRecordStore: SubscriptionAlertRecordStoring {
    private var record: SubscriptionAlertRecord?

    public init(record: SubscriptionAlertRecord? = nil) {
        self.record = record
    }

    public func loadRecord() async throws -> SubscriptionAlertRecord? {
        record
    }

    public func saveRecord(_ record: SubscriptionAlertRecord) async throws {
        self.record = record
    }

    public func clearRecord() async throws {
        record = nil
    }
}

/// 알림 판정 결과입니다. `requests`로 기존 구독 알림을 통째로 교체합니다.
public struct SubscriptionAlertDecision: Equatable, Sendable {
    /// 현재 사용자에게 보여줄 알림입니다(스누즈 중이면 미뤄 둔 알림).
    public var alert: SubscriptionAlert
    public var requests: [SubscriptionNotificationRequest]
    public var isSnoozed: Bool
    /// 다음 재알림 시각입니다. 없으면 `nil`입니다.
    public var nextReminderDate: Date?
    public var updatedRecord: SubscriptionAlertRecord

    public init(
        alert: SubscriptionAlert,
        requests: [SubscriptionNotificationRequest],
        isSnoozed: Bool,
        nextReminderDate: Date?,
        updatedRecord: SubscriptionAlertRecord
    ) {
        self.alert = alert
        self.requests = requests
        self.isSnoozed = isSnoozed
        self.nextReminderDate = nextReminderDate
        self.updatedRecord = updatedRecord
    }

    public var shouldNotifyImmediately: Bool {
        requests.contains(where: \.isImmediate)
    }
}

/// 구독 상태를 알림 예약 계획으로 바꾸는 순수 판정기입니다.
///
/// - 상태 전이(지문 변화)가 있을 때만 즉시 알립니다. 만료 임박은 남은
///   일수가 바뀔 때마다 다시 알립니다.
/// - 종료일이 알려져 있으면 앱을 열지 않아도 7일 전 아침 9시와 종료일
///   아침 9시에 알림이 가도록 미리 예약합니다.
/// - "내일 다시 알림" 중에는 재알림만 예약하고, 더 심각한 상태로
///   전이하면 스누즈를 깨고 즉시 알립니다.
public struct SubscriptionNotificationPlanner: Sendable {
    private let monitor: SubscriptionMonitor

    public init(monitor: SubscriptionMonitor = SubscriptionMonitor()) {
        self.monitor = monitor
    }

    public func decide(
        state: SubscriptionState,
        previous: SubscriptionAlertRecord?,
        now: Date,
        calendar: Calendar = .current
    ) -> SubscriptionAlertDecision {
        // 종료일은 사용자가 입력해 기록에 저장한 값이 원본입니다.
        // 상태 제공자가 종료일을 넘기지 않아도 기록 값으로 평가합니다.
        let effectiveState = SubscriptionState(
            expiryDate: state.expiryDate ?? previous?.expiryDate,
            totalQuotaBytes: state.totalQuotaBytes,
            usedQuotaBytes: state.usedQuotaBytes,
            previousTotalQuotaBytes: state.previousTotalQuotaBytes
                ?? previous?.lastSeenTotalQuotaBytes
        )
        let alert = monitor.evaluate(state: effectiveState, now: now)
        var record = previous ?? SubscriptionAlertRecord()
        record.lastSeenTotalQuotaBytes = state.totalQuotaBytes
        record.expiryDate = effectiveState.expiryDate
        record.updatedAt = now

        if alert == .none {
            return decideWhenResolved(
                state: effectiveState,
                record: record,
                now: now,
                calendar: calendar
            )
        }
        return decideWhenAlerting(
            alert: alert,
            state: effectiveState,
            record: record,
            now: now,
            calendar: calendar
        )
    }

    /// 현재 알림을 내일 아침 9시로 미룹니다. 미룰 알림이 없으면 `nil`입니다.
    public func snooze(
        previous: SubscriptionAlertRecord?,
        now: Date,
        calendar: Calendar = .current
    ) -> SubscriptionAlertDecision? {
        guard var record = previous,
              let fingerprint = record.snoozedFingerprint ?? record.lastNotifiedFingerprint,
              let alert = SubscriptionAlert(fingerprint: fingerprint),
              alert != .none
        else {
            return nil
        }
        let until = monitor.nextMorning(from: now, calendar: calendar)
        record.snoozedUntil = until
        record.snoozedFingerprint = fingerprint
        record.updatedAt = now
        return SubscriptionAlertDecision(
            alert: alert,
            requests: [SubscriptionNotificationRequest(alert: alert, fireDate: until)],
            isSnoozed: true,
            nextReminderDate: until,
            updatedRecord: record
        )
    }

    // MARK: - 내부 판정

    private func decideWhenResolved(
        state: SubscriptionState,
        record: SubscriptionAlertRecord,
        now: Date,
        calendar: Calendar
    ) -> SubscriptionAlertDecision {
        var record = record
        // 미뤄 둔 재알림 약속은 상태가 해소돼도 지킵니다.
        if let until = record.snoozedUntil, let snoozed = record.snoozedAlert, snoozed != .none {
            if until > now {
                return SubscriptionAlertDecision(
                    alert: snoozed,
                    requests: [SubscriptionNotificationRequest(alert: snoozed, fireDate: until)],
                    isSnoozed: true,
                    nextReminderDate: until,
                    updatedRecord: record
                )
            }
            record.snoozedUntil = nil
            record.snoozedFingerprint = nil
            record.lastNotifiedFingerprint = snoozed.fingerprint
            record.lastNotifiedAt = now
            return SubscriptionAlertDecision(
                alert: snoozed,
                requests: [SubscriptionNotificationRequest(alert: snoozed, fireDate: nil)],
                isSnoozed: false,
                nextReminderDate: nil,
                updatedRecord: record
            )
        }
        record.lastNotifiedFingerprint = nil
        record.lastNotifiedAt = nil
        record.snoozedUntil = nil
        record.snoozedFingerprint = nil
        let requests = futureExpiryRequests(state: state, now: now, calendar: calendar)
        return SubscriptionAlertDecision(
            alert: .none,
            requests: requests,
            isSnoozed: false,
            nextReminderDate: requests.compactMap(\.fireDate).min(),
            updatedRecord: record
        )
    }

    private func decideWhenAlerting(
        alert: SubscriptionAlert,
        state: SubscriptionState,
        record: SubscriptionAlertRecord,
        now: Date,
        calendar: Calendar
    ) -> SubscriptionAlertDecision {
        var record = record
        if let until = record.snoozedUntil {
            let snoozedSeverity = record.snoozedAlert?.kind.severity ?? alert.kind.severity
            let escalated = alert.kind.severity > snoozedSeverity
                && alert.fingerprint != record.snoozedFingerprint
            if until > now, !escalated {
                record.snoozedFingerprint = alert.fingerprint
                return SubscriptionAlertDecision(
                    alert: alert,
                    requests: [SubscriptionNotificationRequest(alert: alert, fireDate: until)],
                    isSnoozed: true,
                    nextReminderDate: until,
                    updatedRecord: record
                )
            }
            // 스누즈가 끝났거나 더 심각한 상태가 됐으면 즉시 알립니다.
            record.snoozedUntil = nil
            record.snoozedFingerprint = nil
            return immediateDecision(
                alert: alert,
                state: state,
                record: record,
                now: now,
                calendar: calendar
            )
        }
        if record.lastNotifiedFingerprint == alert.fingerprint {
            // 이미 알린 상태입니다. 종료일 예약만 유지합니다.
            let requests = futureExpiryRequests(state: state, now: now, calendar: calendar)
                .filter { $0.kind == .ended }
            return SubscriptionAlertDecision(
                alert: alert,
                requests: requests,
                isSnoozed: false,
                nextReminderDate: requests.compactMap(\.fireDate).min(),
                updatedRecord: record
            )
        }
        return immediateDecision(
            alert: alert,
            state: state,
            record: record,
            now: now,
            calendar: calendar
        )
    }

    private func immediateDecision(
        alert: SubscriptionAlert,
        state: SubscriptionState,
        record: SubscriptionAlertRecord,
        now: Date,
        calendar: Calendar
    ) -> SubscriptionAlertDecision {
        var record = record
        record.lastNotifiedFingerprint = alert.fingerprint
        record.lastNotifiedAt = now
        var requests = [SubscriptionNotificationRequest(alert: alert, fireDate: nil)]
        // 만료 임박을 알렸으면 종료일 알림도 미리 예약해 둡니다.
        if alert.kind == .endingSoon {
            requests += futureExpiryRequests(state: state, now: now, calendar: calendar)
                .filter { $0.kind == .ended }
        }
        return SubscriptionAlertDecision(
            alert: alert,
            requests: requests,
            isSnoozed: false,
            nextReminderDate: requests.compactMap(\.fireDate).min(),
            updatedRecord: record
        )
    }

    /// 종료일이 미래일 때 7일 전·종료일 아침 9시 예약입니다.
    private func futureExpiryRequests(
        state: SubscriptionState,
        now: Date,
        calendar: Calendar
    ) -> [SubscriptionNotificationRequest] {
        guard let expiryDate = state.expiryDate, expiryDate > now else {
            return []
        }
        var requests: [SubscriptionNotificationRequest] = []
        let threshold = expiryDate.addingTimeInterval(
            -TimeInterval(SubscriptionMonitor.endingSoonThresholdDays) * 86_400
        )
        if threshold > now {
            let morning = morning(on: threshold, calendar: calendar)
            let fireDate = morning > now ? morning : threshold
            let alert = SubscriptionAlert.endingSoon(
                daysLeft: SubscriptionMonitor.endingSoonThresholdDays
            )
            requests.append(SubscriptionNotificationRequest(alert: alert, fireDate: fireDate))
        }
        let expiryMorning = morning(on: expiryDate, calendar: calendar)
        let endedFireDate = expiryMorning > now ? expiryMorning : expiryDate
        if endedFireDate > now {
            requests.append(
                SubscriptionNotificationRequest(alert: .ended, fireDate: endedFireDate)
            )
        }
        return requests
    }

    private func morning(on date: Date, calendar: Calendar) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: startOfDay)
            ?? startOfDay
    }
}
