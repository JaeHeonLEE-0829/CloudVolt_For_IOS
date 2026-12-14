// swiftlint:disable type_body_length
import Foundation
import VaultCore
import XCTest

/// 구독 알림 전이·스누즈·미리 예약 판정 테스트입니다.
final class SubscriptionAlertTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
        return calendar
    }

    private func date(
        year: Int = 2_026,
        month: Int = 12,
        day: Int,
        hour: Int = 15
    ) -> Date {
        calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour)
        ) ?? Date()
    }

    func testEndingSoonNotifiesOncePerDayCount() {
        let planner = SubscriptionNotificationPlanner()
        let expiry = date(day: 20, hour: 15)
        let state = SubscriptionState(
            expiryDate: expiry,
            totalQuotaBytes: 100,
            usedQuotaBytes: 10
        )

        let first = planner.decide(state: state, previous: nil, now: date(day: 13), calendar: calendar)
        XCTAssertEqual(first.alert, .endingSoon(daysLeft: 7))
        XCTAssertTrue(first.shouldNotifyImmediately)
        // 종료일 아침 9시 예약도 함께 걸립니다.
        XCTAssertEqual(first.requests.count, 2)
        XCTAssertEqual(first.requests.last?.kind, .ended)
        XCTAssertEqual(
            first.requests.last?.fireDate,
            date(day: 20, hour: 9)
        )

        // 같은 날 다시 확인해도 중복 알림이 없습니다.
        let again = planner.decide(
            state: state,
            previous: first.updatedRecord,
            now: date(day: 13, hour: 18),
            calendar: calendar
        )
        XCTAssertFalse(again.shouldNotifyImmediately)
        XCTAssertEqual(again.requests.map(\.kind), [.ended])

        // 남은 일수가 줄면 다시 알립니다.
        let nextDay = planner.decide(
            state: state,
            previous: again.updatedRecord,
            now: date(day: 14),
            calendar: calendar
        )
        XCTAssertEqual(nextDay.alert, .endingSoon(daysLeft: 6))
        XCTAssertTrue(nextDay.shouldNotifyImmediately)
    }

    func testFutureExpirySchedulesSevenDaysBeforeAndEnded() {
        let planner = SubscriptionNotificationPlanner()
        let state = SubscriptionState(
            expiryDate: date(day: 31, hour: 15),
            totalQuotaBytes: 100,
            usedQuotaBytes: 10
        )
        let decision = planner.decide(
            state: state,
            previous: nil,
            now: date(day: 13),
            calendar: calendar
        )
        XCTAssertEqual(decision.alert, .none)
        XCTAssertFalse(decision.shouldNotifyImmediately)
        XCTAssertEqual(decision.requests.map(\.kind), [.endingSoon, .ended])
        XCTAssertEqual(decision.requests.first?.fireDate, date(day: 24, hour: 9))
        XCTAssertEqual(decision.requests.last?.fireDate, date(day: 31, hour: 9))
        XCTAssertEqual(decision.nextReminderDate, date(day: 24, hour: 9))
    }

    func testEndedAndOverQuotaTransitions() {
        let planner = SubscriptionNotificationPlanner()
        let now = date(day: 13)

        let ended = planner.decide(
            state: SubscriptionState(
                expiryDate: date(day: 12),
                totalQuotaBytes: 100,
                usedQuotaBytes: 10
            ),
            previous: nil,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(ended.alert, .ended)
        XCTAssertTrue(ended.shouldNotifyImmediately)
        XCTAssertEqual(ended.requests.first?.title, "구독이 끝났어요")

        // 종료에서 용량 초과로 전이하면 다시 알립니다.
        let overQuota = planner.decide(
            state: SubscriptionState(
                expiryDate: date(day: 12),
                totalQuotaBytes: 100,
                usedQuotaBytes: 150
            ),
            previous: ended.updatedRecord,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(overQuota.alert, .overQuota)
        XCTAssertTrue(overQuota.shouldNotifyImmediately)

        // 해소되면 예약이 비워집니다. 종료일의 원본은 기록이라, 상태에
        // 종료일이 없어도 기록 값으로 평가합니다. 그래서 사용자가 종료일을
        // 지운 경우는 기록의 종료일을 지워서 재현합니다.
        var clearedRecord = overQuota.updatedRecord
        clearedRecord.expiryDate = nil
        let resolved = planner.decide(
            state: SubscriptionState(
                expiryDate: nil,
                totalQuotaBytes: 200,
                usedQuotaBytes: 150
            ),
            previous: clearedRecord,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(resolved.alert, .none)
        XCTAssertTrue(resolved.requests.isEmpty)
    }

    func testQuotaShrunkDetectedFromPersistedBaselineOnce() {
        let planner = SubscriptionNotificationPlanner()
        let now = date(day: 13)
        let baseline = planner.decide(
            state: SubscriptionState(expiryDate: nil, totalQuotaBytes: 200, usedQuotaBytes: 10),
            previous: nil,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(baseline.alert, .none)

        let shrunk = planner.decide(
            state: SubscriptionState(expiryDate: nil, totalQuotaBytes: 100, usedQuotaBytes: 10),
            previous: baseline.updatedRecord,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(shrunk.alert, .quotaShrunk)
        XCTAssertTrue(shrunk.shouldNotifyImmediately)

        // 기준값이 새 용량으로 갱신돼 같은 축소를 반복 알리지 않습니다.
        let again = planner.decide(
            state: SubscriptionState(expiryDate: nil, totalQuotaBytes: 100, usedQuotaBytes: 10),
            previous: shrunk.updatedRecord,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(again.alert, .none)
        XCTAssertTrue(again.requests.isEmpty)
    }

    func testSnoozeSchedulesTomorrowMorningAndRenotifies() {
        let planner = SubscriptionNotificationPlanner()
        let now = date(day: 13)
        let state = SubscriptionState(expiryDate: nil, totalQuotaBytes: 100, usedQuotaBytes: 150)
        let alerted = planner.decide(state: state, previous: nil, now: now, calendar: calendar)

        let snoozed = planner.snooze(
            previous: alerted.updatedRecord,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(snoozed?.isSnoozed, true)
        XCTAssertEqual(snoozed?.nextReminderDate, date(day: 14, hour: 9))
        XCTAssertEqual(snoozed?.requests.first?.fireDate, date(day: 14, hour: 9))
        XCTAssertFalse(snoozed?.shouldNotifyImmediately ?? true)

        // 스누즈 중 재확인해도 즉시 알리지 않고 재알림만 유지합니다.
        let during = planner.decide(
            state: state,
            previous: snoozed?.updatedRecord,
            now: date(day: 13, hour: 20),
            calendar: calendar
        )
        XCTAssertTrue(during.isSnoozed)
        XCTAssertFalse(during.shouldNotifyImmediately)

        // 내일 아침이 지나면 다시 알립니다.
        let after = planner.decide(
            state: state,
            previous: during.updatedRecord,
            now: date(day: 14, hour: 10),
            calendar: calendar
        )
        XCTAssertFalse(after.isSnoozed)
        XCTAssertTrue(after.shouldNotifyImmediately)
        XCTAssertEqual(after.alert, .overQuota)
    }

    func testSnoozeEscalationBreaksSnooze() {
        let planner = SubscriptionNotificationPlanner()
        let now = date(day: 13)
        let endingSoonState = SubscriptionState(
            expiryDate: date(day: 16),
            totalQuotaBytes: 100,
            usedQuotaBytes: 10
        )
        let alerted = planner.decide(
            state: endingSoonState,
            previous: nil,
            now: now,
            calendar: calendar
        )
        let snoozed = planner.snooze(
            previous: alerted.updatedRecord,
            now: now,
            calendar: calendar
        )

        // 스누즈 중 용량 초과가 되면 즉시 알립니다.
        let escalated = planner.decide(
            state: SubscriptionState(
                expiryDate: date(day: 16),
                totalQuotaBytes: 100,
                usedQuotaBytes: 150
            ),
            previous: snoozed?.updatedRecord,
            now: date(day: 13, hour: 20),
            calendar: calendar
        )
        XCTAssertEqual(escalated.alert, .overQuota)
        XCTAssertTrue(escalated.shouldNotifyImmediately)
        XCTAssertFalse(escalated.isSnoozed)
    }

    func testSnoozedQuotaShrunkReminderSurvivesBaselineReset() {
        let planner = SubscriptionNotificationPlanner()
        let now = date(day: 13)
        let baseline = planner.decide(
            state: SubscriptionState(expiryDate: nil, totalQuotaBytes: 200, usedQuotaBytes: 10),
            previous: nil,
            now: now,
            calendar: calendar
        )
        let shrunkState = SubscriptionState(
            expiryDate: nil,
            totalQuotaBytes: 100,
            usedQuotaBytes: 10
        )
        let shrunk = planner.decide(
            state: shrunkState,
            previous: baseline.updatedRecord,
            now: now,
            calendar: calendar
        )
        let snoozed = planner.snooze(
            previous: shrunk.updatedRecord,
            now: now,
            calendar: calendar
        )

        // 기준값이 갱신돼 축소 판정은 사라져도 재알림 약속은 유지됩니다.
        let during = planner.decide(
            state: shrunkState,
            previous: snoozed?.updatedRecord,
            now: date(day: 13, hour: 20),
            calendar: calendar
        )
        XCTAssertEqual(during.alert, .quotaShrunk)
        XCTAssertTrue(during.isSnoozed)

        let after = planner.decide(
            state: shrunkState,
            previous: during.updatedRecord,
            now: date(day: 14, hour: 10),
            calendar: calendar
        )
        XCTAssertEqual(after.alert, .quotaShrunk)
        XCTAssertTrue(after.shouldNotifyImmediately)
    }

    func testAlertFingerprintRoundTripAndKoreanText() {
        XCTAssertEqual(
            SubscriptionAlert(fingerprint: "ending-soon:5"),
            .endingSoon(daysLeft: 5)
        )
        XCTAssertEqual(SubscriptionAlert(fingerprint: "over-quota"), .overQuota)
        XCTAssertNil(SubscriptionAlert(fingerprint: "unknown"))
        XCTAssertTrue(
            SubscriptionAlert.endingSoon(daysLeft: 7).koreanMessage.contains("7일")
        )
        XCTAssertEqual(SubscriptionAlertKind.ended.rawValue, "ended")
        XCTAssertEqual(SubscriptionAlertKind.quotaShrunk.rawValue, "quota-shrunk")
    }

    func testCoordinatorRefreshSnoozeAndPersistence() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("subscription-alert-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileSubscriptionAlertRecordStore(directory: directory)
        let scheduler = RecordingSubscriptionScheduler()
        let provider = FixedSubscriptionStateProvider(
            state: SubscriptionState(expiryDate: nil, totalQuotaBytes: 100, usedQuotaBytes: 150)
        )
        let coordinator = SubscriptionAlertCoordinator(
            provider: provider,
            store: store,
            scheduler: scheduler
        )
        let now = date(day: 13)

        let decision = try await coordinator.refresh(now: now, calendar: calendar)
        XCTAssertTrue(decision.shouldNotifyImmediately)
        var scheduled = await scheduler.scheduledRequests
        XCTAssertEqual(scheduled.map(\.kind), [.overQuota])

        // 영속화된 기록 덕분에 같은 상태 재확인 시 중복 알림이 없습니다.
        let again = try await coordinator.refresh(now: now, calendar: calendar)
        XCTAssertFalse(again.shouldNotifyImmediately)

        let snoozed = try await coordinator.snoozeTomorrow(now: now, calendar: calendar)
        XCTAssertEqual(snoozed?.nextReminderDate, date(day: 14, hour: 9))
        scheduled = await scheduler.scheduledRequests
        XCTAssertEqual(scheduled.first?.fireDate, date(day: 14, hour: 9))

        let loaded = try await store.loadRecord()
        XCTAssertEqual(loaded?.snoozedUntil, date(day: 14, hour: 9))
        XCTAssertEqual(loaded?.lastSeenTotalQuotaBytes, 100)

        try await coordinator.clear()
        scheduled = await scheduler.scheduledRequests
        XCTAssertTrue(scheduled.isEmpty)
        let cleared = try await store.loadRecord()
        XCTAssertNil(cleared)
    }

    func testSaveExpiryDatePreservesRecordAndNormalizesDay() async throws {
        let store = InMemorySubscriptionAlertRecordStore(
            record: SubscriptionAlertRecord(
                lastNotifiedFingerprint: "over-quota",
                lastSeenTotalQuotaBytes: 100
            )
        )
        let now = date(day: 13)

        let saved = try await store.saveExpiryDate(
            date(day: 20, hour: 15),
            now: now,
            calendar: calendar
        )
        // 날짜는 해당 날 0시로 정규화되고 나머지 기록은 보존됩니다.
        XCTAssertEqual(saved.expiryDate, date(day: 20, hour: 0))
        XCTAssertEqual(saved.lastNotifiedFingerprint, "over-quota")
        XCTAssertEqual(saved.lastSeenTotalQuotaBytes, 100)
        XCTAssertEqual(saved.updatedAt, now)

        let cleared = try await store.saveExpiryDate(nil, now: now, calendar: calendar)
        XCTAssertNil(cleared.expiryDate)
        XCTAssertEqual(cleared.lastSeenTotalQuotaBytes, 100)
    }

    func testCoordinatorSetExpiryDateSchedulesAndClearsAlerts() async throws {
        let store = InMemorySubscriptionAlertRecordStore()
        let scheduler = RecordingSubscriptionScheduler()
        // 제공자는 종료일을 넘기지 않습니다. 기록에 저장된 종료일로
        // 평가돼야 합니다(Drive API가 종료일을 주지 않는 실제 경로).
        let provider = FixedSubscriptionStateProvider(
            state: SubscriptionState(expiryDate: nil, totalQuotaBytes: 100, usedQuotaBytes: 10)
        )
        let coordinator = SubscriptionAlertCoordinator(
            provider: provider,
            store: store,
            scheduler: scheduler
        )
        let now = date(day: 13)

        // 종료일이 30일 뒤면 7일 전·종료일 예약이 미리 걸립니다.
        let decision = try await coordinator.setExpiryDate(
            date(day: 13, hour: 15).addingTimeInterval(30 * 86_400),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(decision?.alert, SubscriptionAlert.none)
        var scheduled = await scheduler.scheduledRequests
        XCTAssertEqual(Set(scheduled.map(\.kind)), [.endingSoon, .ended])
        XCTAssertEqual(scheduled.count, 2)
        let record = try await store.loadRecord()
        XCTAssertNotNil(record?.expiryDate)

        // 종료일을 지우면 관련 예약이 모두 해제됩니다.
        let cleared = try await coordinator.setExpiryDate(nil, now: now, calendar: calendar)
        XCTAssertEqual(cleared?.alert, SubscriptionAlert.none)
        scheduled = await scheduler.scheduledRequests
        XCTAssertTrue(scheduled.isEmpty)
        let clearedRecord = try await store.loadRecord()
        XCTAssertNil(clearedRecord?.expiryDate)
    }

    func testCoordinatorSetExpiryDateWithinWeekAlertsImmediately() async throws {
        let store = InMemorySubscriptionAlertRecordStore()
        let scheduler = RecordingSubscriptionScheduler()
        let provider = FixedSubscriptionStateProvider(
            state: SubscriptionState(expiryDate: nil, totalQuotaBytes: 100, usedQuotaBytes: 10)
        )
        let coordinator = SubscriptionAlertCoordinator(
            provider: provider,
            store: store,
            scheduler: scheduler
        )

        let decision = try await coordinator.setExpiryDate(
            date(day: 16, hour: 15),
            now: date(day: 13),
            calendar: calendar
        )
        XCTAssertEqual(decision?.alert, .endingSoon(daysLeft: 3))
        XCTAssertEqual(decision?.shouldNotifyImmediately, true)
    }

    func testDriveQuotaMappingGuardsUnlimited() {
        let unlimited = SubscriptionState(quota: nil, expiryDate: nil)
        XCTAssertEqual(unlimited.totalQuotaBytes, Int64.max)
        XCTAssertEqual(unlimited.usedQuotaBytes, 0)
    }
}

private struct FixedSubscriptionStateProvider: SubscriptionStateProviding {
    var state: SubscriptionState

    func currentSubscriptionState() async throws -> SubscriptionState {
        state
    }
}

// swiftlint:enable type_body_length
