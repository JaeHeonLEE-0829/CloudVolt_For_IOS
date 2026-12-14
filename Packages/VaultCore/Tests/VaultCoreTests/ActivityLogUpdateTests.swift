import Foundation
import VaultCore
import XCTest

/// 활동 로그(이슈 #7)와 새 버전 확인(이슈 #6) 코어 테스트입니다.
final class ActivityLogUpdateTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "activity-log-tests-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: tempDirectory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    private func logFileURL() -> URL {
        tempDirectory.appendingPathComponent("activity-log.json")
    }

    // MARK: - 활동 로그

    func testRecordMasksSecretsAndPersistsAcrossStores() async {
        let secret = "dummy-vault-" + "password-value"
        let email = "owner" + "@example.com"
        let store = ActivityLogStore(fileURL: logFileURL())
        await store.record(
            category: .auth,
            message: "로그인 성공 secret=\(secret) 연락처 \(email)",
            secrets: [secret]
        )
        await store.record(category: .browser, message: "실제 Drive 목록 12개 표시")

        let exported = await store.exportText(secrets: [secret])
        XCTAssertFalse(exported.contains(secret))
        XCTAssertFalse(exported.contains(email))
        XCTAssertTrue(exported.contains("[auth/info]"))
        XCTAssertTrue(exported.contains("실제 Drive 목록 12개"))

        // 앱을 다시 켠 상황을 흉내 냅니다: 새 저장소가 파일을 읽습니다.
        let reopened = ActivityLogStore(fileURL: logFileURL())
        let entries = await reopened.allEntries()
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first?.category, .auth)
        XCTAssertFalse(entries[0].message.contains(secret))
    }

    func testRingBufferDropsOldestBeyondEntryLimit() async {
        let store = ActivityLogStore(fileURL: logFileURL(), maxEntries: 3)
        for index in 1 ... 5 {
            await store.record(category: .drive, message: "요청 \(index) 완료")
        }
        let lines = await store.recentLines()
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("요청 3"))
        XCTAssertTrue(lines[2].contains("요청 5"))
    }

    func testRingBufferDropsOldestBeyondByteLimit() async {
        let store = ActivityLogStore(fileURL: logFileURL(), maxBytes: 220)
        for index in 1 ... 10 {
            await store.record(
                category: .transfer,
                message: "전송 단계 \(index) 기록입니다"
            )
        }
        let entries = await store.allEntries()
        XCTAssertLessThan(entries.count, 10)
        XCTAssertTrue(entries.last?.message.contains("10") ?? false)
    }

    func testClearRemovesEntriesAndFile() async {
        let store = ActivityLogStore(fileURL: logFileURL())
        await store.record(category: .setup, message: "초기 설정 단계 통과")
        await store.clear()
        let entries = await store.allEntries()
        XCTAssertTrue(entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: logFileURL().path))
    }

    func testNewlinesAndLongMessagesAreTrimmed() async {
        let store = ActivityLogStore(fileURL: logFileURL())
        let long = String(repeating: "가", count: 800)
        await store.record(category: .app, message: "첫 줄\n둘째 줄 \(long)")
        let entries = await store.allEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertFalse(entries[0].message.contains("\n"))
        XCTAssertLessThanOrEqual(
            entries[0].message.count,
            ActivityLogStore.maxMessageLength
        )
    }

    // MARK: - 새 버전 확인

    func testVersionParsingAndComparison() {
        XCTAssertEqual(AppVersion(parsing: "v1.2.3"), AppVersion(parsing: "1.2.3"))
        XCTAssertEqual(AppVersion(parsing: "1.2"), AppVersion(parsing: "1.2.0"))
        XCTAssertEqual(AppVersion(parsing: "1.2.3+45"), AppVersion(parsing: "1.2.3"))
        XCTAssertTrue(
            (AppVersion(parsing: "0.2.0") ?? AppVersion(components: [0]))
                > (AppVersion(parsing: "0.1.9") ?? AppVersion(components: [0]))
        )
        XCTAssertNil(AppVersion(parsing: ""))
        XCTAssertNil(AppVersion(parsing: "최신"))
        XCTAssertNil(AppVersion(parsing: "1..2"))
    }

    func testParseGitHubReleaseJSON() {
        let json = """
        {"tag_name":"v0.2.0","html_url":"https://example.com/releases/v0.2.0",\
        "published_at":"2026-12-14T00:00:00Z"}
        """
        let release = LatestReleaseInfo.parseGitHubReleaseJSON(Data(json.utf8))
        XCTAssertEqual(release?.version, AppVersion(parsing: "0.2.0"))
        XCTAssertEqual(release?.tagName, "v0.2.0")
        XCTAssertNotNil(release?.publishedAt)
        XCTAssertNil(LatestReleaseInfo.parseGitHubReleaseJSON(Data("{}".utf8)))
        XCTAssertNil(LatestReleaseInfo.parseGitHubReleaseJSON(Data("nope".utf8)))
    }

    func testUpdateCheckPolicyThrottleAndEvaluate() {
        let policy = UpdateCheckPolicy()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(policy.shouldCheck(lastCheckedAt: nil, now: now))
        XCTAssertFalse(
            policy.shouldCheck(
                lastCheckedAt: now.addingTimeInterval(-3_600),
                now: now
            )
        )
        XCTAssertTrue(
            policy.shouldCheck(
                lastCheckedAt: now.addingTimeInterval(-90_000),
                now: now
            )
        )

        let latest = LatestReleaseInfo(
            version: AppVersion(components: [0, 2, 0]),
            tagName: "v0.2.0"
        )
        XCTAssertEqual(
            policy.evaluate(
                currentVersion: AppVersion(components: [0, 1, 0]),
                latest: latest
            ),
            .updateAvailable(latest)
        )
        XCTAssertEqual(
            policy.evaluate(
                currentVersion: AppVersion(components: [0, 2, 0]),
                latest: latest
            ),
            .upToDate
        )
        XCTAssertEqual(
            policy.evaluate(currentVersion: nil, latest: latest),
            .unknown
        )
    }
}
