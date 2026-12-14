import DriveClient
import Foundation

/// 로컬 알림 예약 경계입니다. 실제 구현은 `VaultAppleAdapters`에 있습니다.
public protocol SubscriptionNotificationScheduling: Sendable {
    /// 알림 권한을 요청합니다. 허용됐으면 `true`입니다.
    func requestAuthorization() async throws -> Bool
    /// 기존 구독 알림을 모두 지우고 주어진 요청으로 교체합니다.
    func replaceSubscriptionNotifications(
        _ requests: [SubscriptionNotificationRequest]
    ) async throws
    func cancelSubscriptionNotifications() async throws
}

/// 아무것도 하지 않는 스케줄러입니다(미지원 플랫폼·미리보기 폴백).
public struct NoopSubscriptionNotificationScheduler: SubscriptionNotificationScheduling {
    public init() {}

    public func requestAuthorization() async throws -> Bool {
        false
    }

    public func replaceSubscriptionNotifications(
        _: [SubscriptionNotificationRequest]
    ) async throws {}

    public func cancelSubscriptionNotifications() async throws {}
}

/// 예약 요청을 기록만 하는 스케줄러입니다. 테스트·미리보기용입니다.
public actor RecordingSubscriptionScheduler: SubscriptionNotificationScheduling {
    public private(set) var scheduledRequests: [SubscriptionNotificationRequest] = []
    public private(set) var authorizationRequestCount = 0
    private let grantsAuthorization: Bool

    public init(grantsAuthorization: Bool = true) {
        self.grantsAuthorization = grantsAuthorization
    }

    public func requestAuthorization() async throws -> Bool {
        authorizationRequestCount += 1
        return grantsAuthorization
    }

    public func replaceSubscriptionNotifications(
        _ requests: [SubscriptionNotificationRequest]
    ) async throws {
        scheduledRequests = requests
    }

    public func cancelSubscriptionNotifications() async throws {
        scheduledRequests = []
    }
}

/// 구독 상태 제공 경계입니다. 실제 Drive 호출은 이 경계 뒤에 숨깁니다.
public protocol SubscriptionStateProviding: Sendable {
    func currentSubscriptionState() async throws -> SubscriptionState
}

public extension SubscriptionState {
    /// Drive `about.get` 용량 응답을 구독 상태로 바꿉니다.
    ///
    /// Google One 종료일은 Drive API가 알려 주지 않으므로, 앱이 아는
    /// 종료일(사용자 입력 등)을 `expiryDate`로 주입해야 합니다.
    /// 한도가 없으면(무제한) 용량 초과로 오판하지 않도록 최대값을 씁니다.
    init(
        quota: DriveStorageQuota?,
        expiryDate: Date?,
        previousTotalQuotaBytes: Int64? = nil
    ) {
        self.init(
            expiryDate: expiryDate,
            totalQuotaBytes: quota?.limit ?? Int64.max,
            usedQuotaBytes: quota?.usage ?? 0,
            previousTotalQuotaBytes: previousTotalQuotaBytes
        )
    }
}

/// Drive 용량 조회 기반 구독 상태 제공자입니다.
public struct DriveSubscriptionStateProvider: SubscriptionStateProviding {
    public let client: DriveClient
    private let expiryDateProvider: @Sendable () async -> Date?

    public init(
        client: DriveClient,
        expiryDateProvider: @escaping @Sendable () async -> Date? = { nil }
    ) {
        self.client = client
        self.expiryDateProvider = expiryDateProvider
    }

    public func currentSubscriptionState() async throws -> SubscriptionState {
        let about = try await client.about()
        return await SubscriptionState(
            quota: about.storageQuota,
            expiryDate: expiryDateProvider()
        )
    }
}

/// 구독 알림 실동작 코디네이터입니다.
///
/// 앱 실행·포그라운드 복귀·백그라운드 갱신 때 `refresh()`를 호출하면
/// 상태 조회 → 전이 판정 → 알림 교체 예약 → 영속화까지 한 번에 수행합니다.
/// 알림의 "내일 다시 알림" 액션은 `snoozeTomorrow()`로 연결하세요.
public actor SubscriptionAlertCoordinator {
    private let provider: any SubscriptionStateProviding
    private let store: any SubscriptionAlertRecordStoring
    private let scheduler: any SubscriptionNotificationScheduling
    private let planner: SubscriptionNotificationPlanner

    public init(
        provider: any SubscriptionStateProviding,
        store: any SubscriptionAlertRecordStoring,
        scheduler: any SubscriptionNotificationScheduling,
        planner: SubscriptionNotificationPlanner = SubscriptionNotificationPlanner()
    ) {
        self.provider = provider
        self.store = store
        self.scheduler = scheduler
        self.planner = planner
    }

    @discardableResult
    public func requestAuthorization() async throws -> Bool {
        try await scheduler.requestAuthorization()
    }

    /// 최신 상태를 조회해 알림을 갱신합니다.
    @discardableResult
    public func refresh(
        now: Date = Date(),
        calendar: Calendar = .current
    ) async throws -> SubscriptionAlertDecision {
        let state = try await provider.currentSubscriptionState()
        let previous = try await store.loadRecord()
        let decision = planner.decide(
            state: state,
            previous: previous,
            now: now,
            calendar: calendar
        )
        try await scheduler.replaceSubscriptionNotifications(decision.requests)
        try await store.saveRecord(decision.updatedRecord)
        return decision
    }

    /// 현재 알림을 내일 아침 9시로 미루고 재알림을 예약합니다.
    @discardableResult
    public func snoozeTomorrow(
        now: Date = Date(),
        calendar: Calendar = .current
    ) async throws -> SubscriptionAlertDecision? {
        let previous = try await store.loadRecord()
        guard let decision = planner.snooze(
            previous: previous,
            now: now,
            calendar: calendar
        ) else {
            return nil
        }
        try await scheduler.replaceSubscriptionNotifications(decision.requests)
        try await store.saveRecord(decision.updatedRecord)
        return decision
    }

    /// 사용자가 입력한 Google One 종료일을 저장하고 알림을 다시 평가합니다.
    ///
    /// 종료일을 먼저 영속화한 뒤 `refresh()`로 종료 7일 전·종료일
    /// 예약까지 다시 잡습니다. 상태 조회(Drive 호출)에 실패해도
    /// 종료일 자체는 저장된 상태로 남고, 다음 `refresh()` 때
    /// 반영됩니다. 그 경우 판정 결과 대신 `nil`을 돌려줍니다.
    /// `nil`을 넘기면 종료일을 지우고 관련 예약을 해제합니다.
    @discardableResult
    public func setExpiryDate(
        _ expiryDate: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async throws -> SubscriptionAlertDecision? {
        try await store.saveExpiryDate(expiryDate, now: now, calendar: calendar)
        return try? await refresh(now: now, calendar: calendar)
    }

    /// 예약된 구독 알림과 영속 상태를 모두 지웁니다(로그아웃 등).
    public func clear() async throws {
        try await scheduler.cancelSubscriptionNotifications()
        try await store.clearRecord()
    }
}
