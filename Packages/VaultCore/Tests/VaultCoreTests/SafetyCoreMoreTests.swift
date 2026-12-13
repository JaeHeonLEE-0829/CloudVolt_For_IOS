import Foundation
import VaultCore
import XCTest

/// M8 구독·잠금·공유 큐·파일 프로바이더 코어 테스트입니다.
final class SafetyCoreMoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("safety-core-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    func testSubscriptionAlertsAndPriority() {
        let monitor = SubscriptionMonitor()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let day: TimeInterval = 86_400

        XCTAssertEqual(
            monitor.evaluate(
                state: SubscriptionState(expiryDate: now.addingTimeInterval(30 * day), totalQuotaBytes: 100, usedQuotaBytes: 10),
                now: now
            ),
            .none
        )
        XCTAssertEqual(
            monitor.evaluate(
                state: SubscriptionState(expiryDate: now.addingTimeInterval(3 * day), totalQuotaBytes: 100, usedQuotaBytes: 10),
                now: now
            ),
            .endingSoon(daysLeft: 3)
        )
        XCTAssertEqual(
            monitor.evaluate(
                state: SubscriptionState(expiryDate: now.addingTimeInterval(-day), totalQuotaBytes: 100, usedQuotaBytes: 10),
                now: now
            ),
            .ended
        )
        XCTAssertEqual(
            monitor.evaluate(
                state: SubscriptionState(
                    expiryDate: nil,
                    totalQuotaBytes: 50,
                    usedQuotaBytes: 10,
                    previousTotalQuotaBytes: 100
                ),
                now: now
            ),
            .quotaShrunk
        )
    }

    func testSubscriptionAlertPriority() {
        let monitor = SubscriptionMonitor()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let day: TimeInterval = 86_400

        // 용량 초과가 만료보다 우선합니다.
        XCTAssertEqual(
            monitor.evaluate(
                state: SubscriptionState(expiryDate: now.addingTimeInterval(-day), totalQuotaBytes: 100, usedQuotaBytes: 150),
                now: now
            ),
            .overQuota
        )
        // 만료 임박이 용량 축소보다 우선합니다.
        XCTAssertEqual(
            monitor.evaluate(
                state: SubscriptionState(
                    expiryDate: now.addingTimeInterval(2 * day),
                    totalQuotaBytes: 50,
                    usedQuotaBytes: 10,
                    previousTotalQuotaBytes: 100
                ),
                now: now
            ),
            .endingSoon(daysLeft: 2)
        )
    }

    func testSubscriptionSnoozeAndNextMorning() {
        let monitor = SubscriptionMonitor()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
        let now = calendar.date(from: DateComponents(year: 2_026, month: 12, day: 13, hour: 15)) ?? Date()

        let overQuota = SubscriptionState(expiryDate: nil, totalQuotaBytes: 100, usedQuotaBytes: 200)
        XCTAssertEqual(
            monitor.evaluate(state: overQuota, now: now, snoozedUntil: now.addingTimeInterval(3_600)),
            .none
        )
        XCTAssertEqual(
            monitor.evaluate(state: overQuota, now: now, snoozedUntil: now.addingTimeInterval(-3_600)),
            .overQuota
        )

        let morning = monitor.nextMorning(from: now, calendar: calendar)
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: morning)
        XCTAssertEqual(components.year, 2_026)
        XCTAssertEqual(components.month, 12)
        XCTAssertEqual(components.day, 14)
        XCTAssertEqual(components.hour, 9)
        XCTAssertEqual(components.minute, 0)
    }

    // MARK: - 앱 잠금

    func testAppLockTransitions() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var machine = AppLockStateMachine(isEnabled: true, interval: .fiveMinutes)
        XCTAssertTrue(machine.isLocked, "잠금이 켜져 있으면 시작부터 잠겨 있어야 합니다")
        machine.unlock()
        XCTAssertFalse(machine.isLocked)

        machine.appDidEnterBackground(now: now)
        XCTAssertFalse(machine.appWillEnterForeground(now: now.addingTimeInterval(60)))
        XCTAssertFalse(machine.isLocked)

        machine.appDidEnterBackground(now: now)
        XCTAssertTrue(machine.appWillEnterForeground(now: now.addingTimeInterval(300)))
        XCTAssertTrue(machine.isLocked)

        machine.unlock()
        machine.lockNow()
        XCTAssertTrue(machine.isLocked)
    }

    func testAppLockImmediateAndDisabled() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var immediate = AppLockStateMachine(isEnabled: true, interval: .immediate)
        immediate.unlock()
        immediate.appDidEnterBackground(now: now)
        XCTAssertTrue(immediate.isLocked)
        XCTAssertTrue(immediate.appWillEnterForeground(now: now))

        var disabled = AppLockStateMachine(isEnabled: false, interval: .immediate)
        XCTAssertFalse(disabled.isLocked)
        disabled.appDidEnterBackground(now: now)
        XCTAssertFalse(disabled.appWillEnterForeground(now: now.addingTimeInterval(10_000)))
        disabled.lockNow()
        XCTAssertFalse(disabled.isLocked)

        XCTAssertEqual(AutoLockInterval.allCases.map(\.koreanLabel), ["즉시", "1분", "5분", "15분"])
    }

    // MARK: - 공유 큐

    func testShareQueueRoundTrip() throws {
        let queue = ShareUploadQueue(directory: tempDirectory.appendingPathComponent("share", isDirectory: true))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // NFD로 들어온 한글 파일명은 NFC로 정규화됩니다.
        let nfdName = "사진.jpg".decomposedStringWithCanonicalMapping
        let first = try queue.enqueue(
            fileName: nfdName,
            data: Data("jpeg-bytes".utf8),
            targetFolderPath: "/사진/2026/",
            now: now
        )
        let second = try queue.enqueue(
            fileName: "메모.txt",
            data: Data("memo".utf8),
            targetFolderPath: "",
            now: now.addingTimeInterval(60)
        )
        XCTAssertEqual(first.fileName, "사진.jpg")
        XCTAssertEqual(first.targetFolderPath, "사진/2026")
        XCTAssertEqual(first.byteCount, 10)

        XCTAssertEqual(try queue.pending().map(\.id), [first.id, second.id])
        XCTAssertEqual(try queue.stagedData(for: first), Data("jpeg-bytes".utf8))

        try queue.markHandedOff(id: first.id)
        XCTAssertEqual(try queue.pending().map(\.id), [second.id])
        XCTAssertThrowsError(try queue.stagedData(for: first))
        // 이미 가져간 항목을 다시 표시해도 오류가 나지 않습니다.
        try queue.markHandedOff(id: first.id)
    }

    func testShareQueueRejectsBadFileName() {
        let queue = ShareUploadQueue(directory: tempDirectory.appendingPathComponent("share", isDirectory: true))
        XCTAssertThrowsError(
            try queue.enqueue(fileName: "../evil.txt", data: Data(), targetFolderPath: "", now: Date())
        )
        XCTAssertThrowsError(
            try queue.enqueue(fileName: "  ", data: Data(), targetFolderPath: "", now: Date())
        )
    }

    // MARK: - 파일 프로바이더 코어

    func testFileProviderIdentifierRoundTrip() {
        for identifier in [FileProviderIdentifier.root, .workingSet, .item("drive-file-id")] {
            XCTAssertEqual(FileProviderIdentifier(rawValue: identifier.rawValue), identifier)
        }
        XCTAssertEqual(FileProviderIdentifier(rawValue: "NSFileProviderRootContainerItemIdentifier"), .root)
        XCTAssertEqual(
            FileProviderIdentifier(rawValue: "NSFileProviderWorkingSetContainerItemIdentifier"),
            .workingSet
        )
        XCTAssertEqual(FileProviderIdentifier.item("abc").rawValue, "abc")
        XCTAssertEqual(FileProviderMemoryBudget.maxEnumerationPageSize, 200)
        XCTAssertEqual(FileProviderMemoryBudget.maxInMemoryDownloadBytes, 8_000_000)
    }

    func testFileProviderItemModelNormalizesName() {
        let item = VaultFileProviderItemModel(
            id: "1",
            parentID: nil,
            name: "문서.pdf".decomposedStringWithCanonicalMapping,
            isDirectory: false,
            size: 123
        )
        XCTAssertEqual(item.name, "문서.pdf")
        XCTAssertNil(item.modifiedAt)
    }
}
