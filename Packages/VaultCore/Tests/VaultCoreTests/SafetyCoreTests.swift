import Foundation
import VaultCore
import XCTest

/// M8 안전 백업·진단·구독·잠금·공유 큐·파일 프로바이더 코어 테스트입니다.
final class SafetyCoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("safety-core-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    private func backupStore(
        maxSnapshots: Int = 14,
        maxTotalBytes: Int64 = 50_000_000,
        maxFileBytes: Int64 = 20_000_000,
        minFreeBytes: Int64 = 32_000_000,
        freeBytes: Int64 = Int64.max
    ) -> SafetyBackupStore {
        SafetyBackupStore(
            directory: tempDirectory.appendingPathComponent("backups", isDirectory: true),
            maxSnapshots: maxSnapshots,
            maxTotalBytes: maxTotalBytes,
            maxFileBytes: maxFileBytes,
            minFreeBytes: minFreeBytes,
            freeBytesProvider: { freeBytes }
        )
    }

    private func stateFiles() -> [LocalStateFile] {
        [
            LocalStateFile(name: "settings.json", data: Data(#"{"theme":"dark"}"#.utf8)),
            LocalStateFile(name: "favorites.json", data: Data(#"["a"]"#.utf8)),
        ]
    }

    // MARK: - 안전 백업

    func testBackupCreateListVerifyAndRestore() throws {
        let store = backupStore()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let metadata = try store.createSnapshot(reason: .daily, files: stateFiles(), now: now)

        XCTAssertEqual(metadata.reason, .daily)
        XCTAssertEqual(metadata.fileCount, 2)
        XCTAssertEqual(metadata.totalBytes, Int64(stateFiles().reduce(0) { $0 + $1.data.count }))
        XCTAssertEqual(metadata.sha256Hex.count, 64)

        let listed = try store.listSnapshots()
        XCTAssertEqual(listed.map(\.id), [metadata.id])
        XCTAssertTrue(store.verify(snapshotID: metadata.id))

        let restored = try store.restoreFiles(snapshotID: metadata.id)
        XCTAssertEqual(restored, stateFiles())
    }

    func testBackupExcludesIndexCacheAndThumbnailFiles() throws {
        let store = backupStore()
        let files = stateFiles() + [
            LocalStateFile(name: "name-index.sqlite", data: Data("index".utf8)),
            LocalStateFile(name: "thumb-CACHE.bin", data: Data("cache".utf8)),
            LocalStateFile(name: "thumbnail-store.json", data: Data("{}".utf8)),
        ]
        let metadata = try store.createSnapshot(reason: .manual, files: files, now: Date())
        XCTAssertEqual(metadata.fileCount, 2)
        let restored = try store.restoreFiles(snapshotID: metadata.id)
        XCTAssertEqual(restored.map(\.name), ["settings.json", "favorites.json"])
    }

    func testBackupRejectsPathEscapingFileNames() {
        let store = backupStore()
        for badName in ["../evil.json", "sub/dir.json", "/abs.json", "..", ""] {
            XCTAssertThrowsError(
                try store.createSnapshot(
                    reason: .manual,
                    files: [LocalStateFile(name: badName, data: Data("{}".utf8))],
                    now: Date()
                ),
                "이름 \(badName)은 거부되어야 합니다"
            )
        }
    }

    func testBackupGuardsFileTotalAndFreeSpace() {
        let bigFile = LocalStateFile(name: "settings.json", data: Data(count: 100))
        XCTAssertThrowsError(
            try backupStore(maxFileBytes: 10).createSnapshot(reason: .manual, files: [bigFile], now: Date())
        )
        XCTAssertThrowsError(
            try backupStore(maxTotalBytes: 50).createSnapshot(reason: .manual, files: [bigFile], now: Date())
        )
        XCTAssertThrowsError(
            try backupStore(minFreeBytes: 1_000, freeBytes: 500)
                .createSnapshot(reason: .manual, files: stateFiles(), now: Date())
        )
        XCTAssertThrowsError(
            try backupStore().createSnapshot(
                reason: .manual,
                files: [LocalStateFile(name: "cache.json", data: Data("{}".utf8))],
                now: Date()
            ),
            "제외 대상만 있으면 빈 백업으로 거부되어야 합니다"
        )
    }

    func testCorruptedSnapshotFailsVerifyAndRestore() throws {
        let store = backupStore()
        let metadata = try store.createSnapshot(reason: .beforeRestore, files: stateFiles(), now: Date())
        let blobURL = tempDirectory
            .appendingPathComponent("backups/\(metadata.id)/0.blob")
        try Data("tampered".utf8).write(to: blobURL)

        XCTAssertFalse(store.verify(snapshotID: metadata.id))
        XCTAssertThrowsError(try store.restoreFiles(snapshotID: metadata.id))
        XCTAssertFalse(store.verify(snapshotID: "없는-스냅샷"))
    }

    func testAutomaticReasonCoversNewBuildAndOncePerDay() throws {
        let store = backupStore()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(try store.automaticReason(build: "2", lastBuild: "1", now: now), .newBuild)
        XCTAssertEqual(try store.automaticReason(build: "2", lastBuild: "2", now: now), .daily)

        let today = try store.createSnapshot(reason: .newBuild, files: stateFiles(), now: now)
        XCTAssertNil(try store.automaticReason(build: "2", lastBuild: "2", now: now))
        let tomorrow = now.addingTimeInterval(86_400)
        XCTAssertEqual(try store.automaticReason(build: "2", lastBuild: "2", now: tomorrow), .daily)

        // 오늘 것이 손상됐으면 다시 만듭니다.
        try Data("tampered".utf8).write(to: tempDirectory.appendingPathComponent("backups/\(today.id)/0.blob"))
        XCTAssertEqual(try store.automaticReason(build: "2", lastBuild: "2", now: now), .daily)

        try store.removeAll()
        XCTAssertEqual(try store.listSnapshots(), [])
        try store.removeAll()
    }

    func testPruneKeepsNewestSnapshots() throws {
        let store = backupStore(maxSnapshots: 3)
        var ids: [String] = []
        for offset in 0 ..< 5 {
            let metadata = try store.createSnapshot(
                reason: .daily,
                files: stateFiles(),
                now: Date(timeIntervalSince1970: 1_700_000_000 + TimeInterval(offset * 86_400))
            )
            ids.append(metadata.id)
        }
        let removed = try store.prune()
        XCTAssertEqual(Set(removed), Set(ids.prefix(2)))
        XCTAssertEqual(try store.listSnapshots().map(\.id), Array(ids.suffix(3).reversed()))
    }

    func testPruneProtectsMinimumGoodSnapshots() throws {
        // 최신 2개만 유지하는 설정이어도 양호한 백업 3개는 보호됩니다.
        let store = backupStore(maxSnapshots: 2)
        var ids: [String] = []
        for offset in 0 ..< 5 {
            let metadata = try store.createSnapshot(
                reason: .daily,
                files: stateFiles(),
                now: Date(timeIntervalSince1970: 1_700_000_000 + TimeInterval(offset * 86_400))
            )
            ids.append(metadata.id)
        }
        let removed = try store.prune()
        XCTAssertEqual(Set(removed), Set(ids.prefix(2)))
        XCTAssertEqual(try store.listSnapshots().count, 3)
    }

    func testPruneProtectsGoodBackupsWhenNewestAreCorrupted() throws {
        let store = backupStore(maxSnapshots: 2)
        var ids: [String] = []
        for offset in 0 ..< 6 {
            let metadata = try store.createSnapshot(
                reason: .daily,
                files: stateFiles(),
                now: Date(timeIntervalSince1970: 1_700_000_000 + TimeInterval(offset * 86_400))
            )
            ids.append(metadata.id)
        }
        // 최신 3개를 손상시키면, 그 아래 양호한 3개가 보호되어야 합니다.
        for id in ids.suffix(3) {
            let blobURL = tempDirectory.appendingPathComponent("backups/\(id)/0.blob")
            try Data("tampered".utf8).write(to: blobURL)
        }
        let removed = try store.prune()
        // 손상된 ids[3]만 지워지고, 양호한 ids[0...2]는 모두 보호됩니다.
        XCTAssertEqual(removed, [ids[3]])
        let remaining = try Set(store.listSnapshots().map(\.id))
        XCTAssertTrue(Set(ids.prefix(3)).isSubset(of: remaining), "양호한 백업이 보호되어야 합니다")
    }

    func testStateFileHealth() {
        XCTAssertEqual(checkStateFileHealth(name: "settings.json", data: Data(#"{"a":1}"#.utf8)), .ok)
        XCTAssertEqual(checkStateFileHealth(name: "settings.json", data: Data("{broken".utf8)), .bad)
        XCTAssertEqual(checkStateFileHealth(name: "settings.json", data: Data()), .bad)
        XCTAssertEqual(checkStateFileHealth(name: "memo.txt", data: Data("메모".utf8)), .ok)
        XCTAssertEqual(
            checkStateFileHealth(name: "index.sqlite", data: Data("SQLite format 3\u{0}rest".utf8)),
            .ok
        )
        XCTAssertEqual(checkStateFileHealth(name: "index.sqlite", data: Data("nope".utf8)), .bad)
        XCTAssertEqual(checkStateFileHealth(name: "blob.bin", data: Data([0x01, 0x02])), .other)
    }

    func testDecryptedBackupPlanCountsFilesOnly() {
        let items = [
            VaultItemSummary(id: "1", name: "폴더", isDirectory: true, size: 0),
            VaultItemSummary(id: "2", name: "a.txt", isDirectory: false, size: 100),
            VaultItemSummary(id: "3", name: "b.txt", isDirectory: false, size: 250),
        ]
        let plan = makeDecryptedBackupPlan(items: items)
        XCTAssertEqual(plan, DecryptedBackupPlan(fileCount: 2, totalBytes: 350))
    }

    // MARK: - 진단 마스킹

    func testMaskingHidesSecretsTokensIDsAndEmail() {
        let builder = DiagnosticReportBuilder()
        let secret = "super-secret-password-value"
        let bearer = "ya29.AHES6ZRnVeryLongAccessTokenValue1234567890"
        let fileID = "1AbCdEfGhIjKlMnOpQrStUvWxYz012345"
        let encryptedName = "0123456789abcdefghijklmnopqrstuv0123"
        let email = "user.name+tag@example.com"
        let text = """
        password=\(secret) client_secret: abcdefghij1234567890
        Authorization: Bearer \(bearer)
        drive file \(fileID) name \(encryptedName).bin contact \(email) token=tok-value-123
        """
        let masked = builder.maskedText(text, secrets: [secret])
        for leaked in [secret, bearer, fileID, encryptedName, email, "abcdefghij1234567890", "tok-value-123"] {
            XCTAssertFalse(masked.contains(leaked), "\(leaked)가 마스킹되지 않았습니다: \(masked)")
        }
        XCTAssertTrue(masked.contains("Bearer"))
        XCTAssertTrue(masked.contains("password="))
    }

    func testMaskingLeavesNoTraceOfImages() {
        let builder = DiagnosticReportBuilder()
        let mask = DiagnosticReportBuilder.maskPlaceholder
        XCTAssertEqual(builder.maskedText("삭제: 가족 여행/바다 (1).JPG 실패"), "삭제: \(mask) 실패")
        XCTAssertEqual(builder.maskedText("이름 바꿈: 하나.heic → 둘.png"), "이름 바꿈: \(mask)")
        XCTAssertEqual(builder.maskedText("본문: data:image/png;base64,iVBORw0KGgo= 끝"), "본문: \(mask) 끝")
        XCTAssertEqual(builder.maskedText("열기 하나.jpg: 둘.png: 거절"), "\(mask): 거절")
        XCTAssertEqual(builder.maskedText("첫 줄\nIMG_0001.jpeg"), "첫 줄\n\(mask)")
        XCTAssertEqual(builder.maskedText("앱 버전: 0.2.29, 파일 3개"), "앱 버전: 0.2.29, 파일 3개")
    }

    func testMakeReportHasKoreanHeaderAndMasksValues() {
        let builder = DiagnosticReportBuilder()
        let report = builder.makeReport(
            appVersion: "1.0.0",
            osVersion: "iOS 18.2",
            indexState: "정상 (항목 42개)",
            transferSummary: "업로드 2개 완료",
            extraLines: ["마지막 오류: token=should-not-appear"],
            secrets: ["should-not-appear"]
        )
        XCTAssertTrue(report.contains("진단 리포트"))
        XCTAssertTrue(report.contains("앱 버전: 1.0.0"))
        XCTAssertTrue(report.contains("색인 상태: 정상 (항목 42개)"))
        XCTAssertFalse(report.contains("should-not-appear"))
    }

    // MARK: - 구독 모니터
}
