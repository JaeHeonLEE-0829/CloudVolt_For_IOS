// swiftlint:disable file_length type_body_length
import Foundation
import VaultCore
import XCTest

// MARK: - 압축 해제 계획

final class ArchiveExtractPlannerTests: XCTestCase {
    private func entry(
        _ path: String,
        isDirectory: Bool = false,
        size: Int64 = 100,
        compressed: Int64 = 50,
        isSymlink: Bool = false,
        isEncrypted: Bool = false
    ) -> ArchiveEntrySummary {
        ArchiveEntrySummary(
            path: path,
            isDirectory: isDirectory,
            uncompressedSize: size,
            compressedSize: compressed,
            isSymlink: isSymlink,
            isEncrypted: isEncrypted
        )
    }

    func testZipSlipPathsAreBlocked() {
        let unsafe = [
            "../evil.txt",
            "폴더/../../evil.txt",
            "/절대/경로.txt",
            "C:\\evil.txt",
            "C:/evil.txt",
            "..\\evil.txt",
            "\\\\서버\\공유\\evil.txt",
        ]
        for path in unsafe {
            XCTAssertThrowsError(
                try ArchiveExtractPlanner.plan(archiveName: "a.zip", entries: [entry(path)])
            ) { error in
                guard case ArchiveExtractError.unsafeEntryPath = error else {
                    return XCTFail("unsafeEntryPath가 아님: \(path) → \(error)")
                }
            }
        }
    }

    func testSafeBackslashPathIsConvertedWithWarning() throws {
        let plan = try ArchiveExtractPlanner.plan(
            archiveName: "a.zip",
            entries: [entry("폴더\\파일.txt")],
            options: ArchiveExtractOptions(wrapMode: .none)
        )
        XCTAssertEqual(plan.entries.first?.outputPath, "폴더/파일.txt")
        XCTAssertTrue(plan.warnings.contains(where: { $0.contains("백슬래시") }))
    }

    func testSymlinkIsBlocked() {
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.plan(
                archiveName: "a.zip",
                entries: [entry("링크", isSymlink: true)]
            )
        ) { error in
            guard case ArchiveExtractError.symlinkBlocked = error else {
                return XCTFail("symlinkBlocked가 아님: \(error)")
            }
        }
    }

    func testCaseAndNFCCollisionPairsAreBlocked() {
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.plan(
                archiveName: "a.zip",
                entries: [entry("사진.jpg"), entry("사진.JPG")],
                options: ArchiveExtractOptions(wrapMode: .none)
            )
        ) { error in
            guard case ArchiveExtractError.entryNameCollision = error else {
                return XCTFail("entryNameCollision이 아님: \(error)")
            }
        }
        let nfd = "한글.txt".decomposedStringWithCanonicalMapping
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.plan(
                archiveName: "a.zip",
                entries: [entry("한글.txt"), entry(nfd)],
                options: ArchiveExtractOptions(wrapMode: .none)
            )
        )
        // 폴더 대소문자만 다른 경우도 충돌입니다.
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.plan(
                archiveName: "a.zip",
                entries: [entry("Album/a.txt"), entry("album/b.txt")],
                options: ArchiveExtractOptions(wrapMode: .none)
            )
        )
        // 파일 아래에 항목이 있는 경우도 충돌입니다.
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.plan(
                archiveName: "a.zip",
                entries: [entry("a"), entry("a/b.txt")],
                options: ArchiveExtractOptions(wrapMode: .none)
            )
        )
    }

    func testDuplicateDirectoryEntriesAreMerged() throws {
        let plan = try ArchiveExtractPlanner.plan(
            archiveName: "a.zip",
            entries: [
                entry("폴더", isDirectory: true, size: 0, compressed: 0),
                entry("폴더/", isDirectory: true, size: 0, compressed: 0),
                entry("폴더/파일.txt"),
            ]
        )
        XCTAssertEqual(plan.entries.count, 2)
        XCTAssertNil(plan.targetFolderName)
    }

    func testExistingConflictWithoutPolicyAsks() {
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.plan(
                archiveName: "a.zip",
                entries: [entry("파일.txt")],
                options: ArchiveExtractOptions(wrapMode: .none),
                existingNames: ["파일.TXT"]
            )
        ) { error in
            guard case ArchiveExtractError.existingNameConflict = error else {
                return XCTFail("existingNameConflict가 아님: \(error)")
            }
        }
    }

    func testExistingConflictPolicies() throws {
        let skipPlan = try ArchiveExtractPlanner.plan(
            archiveName: "a.zip",
            entries: [entry("파일.txt"), entry("다른.txt")],
            options: ArchiveExtractOptions(wrapMode: .none, conflictPolicy: .skip),
            existingNames: ["파일.txt"]
        )
        XCTAssertEqual(skipPlan.entries.first?.action, .skip)
        XCTAssertEqual(skipPlan.totalExpandedBytes, 100)

        let keepBothPlan = try ArchiveExtractPlanner.plan(
            archiveName: "a.zip",
            entries: [entry("파일.txt")],
            options: ArchiveExtractOptions(wrapMode: .none, conflictPolicy: .keepBoth),
            existingNames: ["파일.txt", "파일 (1).txt"]
        )
        XCTAssertEqual(keepBothPlan.entries.first?.action, .rename)
        XCTAssertEqual(keepBothPlan.entries.first?.outputPath, "파일 (2).txt")

        let replacePlan = try ArchiveExtractPlanner.plan(
            archiveName: "a.zip",
            entries: [entry("파일.txt")],
            options: ArchiveExtractOptions(wrapMode: .none, conflictPolicy: .replace),
            existingNames: ["파일.txt"]
        )
        XCTAssertEqual(replacePlan.entries.first?.action, .extract)
        XCTAssertEqual(replacePlan.entries.first?.replacesExisting, true)
    }

    func testWrapAutoSingleRootAndMultiRoot() throws {
        let single = try ArchiveExtractPlanner.plan(
            archiveName: "사진.zip",
            entries: [entry("앨범", isDirectory: true, size: 0, compressed: 0), entry("앨범/a.jpg")]
        )
        XCTAssertNil(single.targetFolderName)
        XCTAssertEqual(single.entries.last?.outputPath, "앨범/a.jpg")

        let multi = try ArchiveExtractPlanner.plan(
            archiveName: "사진.zip",
            entries: [entry("a.jpg"), entry("b.jpg")]
        )
        XCTAssertEqual(multi.targetFolderName, "사진")
        XCTAssertEqual(multi.entries.first?.outputPath, "사진/a.jpg")

        let tarGz = try ArchiveExtractPlanner.plan(
            archiveName: "백업.tar.gz",
            entries: [entry("a.txt"), entry("b.txt")]
        )
        XCTAssertEqual(tarGz.targetFolderName, "백업")
    }

    func testWrapFolderConflictKeepBothRenamesFolder() throws {
        let plan = try ArchiveExtractPlanner.plan(
            archiveName: "사진.zip",
            entries: [entry("a.jpg"), entry("b.jpg")],
            options: ArchiveExtractOptions(conflictPolicy: .keepBoth),
            existingNames: ["사진"]
        )
        XCTAssertEqual(plan.targetFolderName, "사진 (1)")
        XCTAssertEqual(plan.entries.first?.outputPath, "사진 (1)/a.jpg")
        XCTAssertEqual(plan.entries.first?.action, .rename)
    }

    func testCustomWrapNameValidation() throws {
        let plan = try ArchiveExtractPlanner.plan(
            archiveName: "a.zip",
            entries: [entry("파일.txt")],
            options: ArchiveExtractOptions(wrapMode: .custom("내 폴더"))
        )
        XCTAssertEqual(plan.targetFolderName, "내 폴더")
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.plan(
                archiveName: "a.zip",
                entries: [entry("파일.txt")],
                options: ArchiveExtractOptions(wrapMode: .custom("잘못/된이름"))
            )
        ) { error in
            XCTAssertEqual(error as? ArchiveExtractError, .invalidWrapName)
        }
    }

    func testCompressionBombLimits() {
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.plan(
                archiveName: "a.zip",
                entries: [entry("큰파일.bin", size: 10_000, compressed: 9_000)],
                options: ArchiveExtractOptions(maxExpandedBytes: 1_000)
            )
        ) { error in
            guard case ArchiveExtractError.expandedSizeLimitExceeded = error else {
                return XCTFail("expandedSizeLimitExceeded가 아님: \(error)")
            }
        }
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.plan(
                archiveName: "a.zip",
                entries: [entry("폭탄.bin", size: 1_000_000, compressed: 100)],
                options: ArchiveExtractOptions(maxCompressionRatio: 100)
            )
        ) { error in
            XCTAssertEqual(error as? ArchiveExtractError, .compressionRatioLimitExceeded)
        }
    }

    func testInsufficientSpace() {
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.plan(
                archiveName: "a.zip",
                entries: [entry("파일.bin", size: 5_000, compressed: 4_000)],
                options: ArchiveExtractOptions(availableBytes: 1_000)
            )
        ) { error in
            guard case ArchiveExtractError.insufficientSpace = error else {
                return XCTFail("insufficientSpace가 아님: \(error)")
            }
        }
    }

    func testOriginalDispositionRequiresFullUpload() {
        XCTAssertEqual(
            ArchiveExtractPlanner.originalDispositionDecision(
                disposition: .trashAfterUpload,
                uploadConfirmedFraction: 1.0
            ),
            .moveToTrash
        )
        for fraction in [0.0, 0.5, 0.999, 1.1, Double.nan] {
            XCTAssertEqual(
                ArchiveExtractPlanner.originalDispositionDecision(
                    disposition: .trashAfterUpload,
                    uploadConfirmedFraction: fraction
                ),
                .kept
            )
        }
        XCTAssertEqual(
            ArchiveExtractPlanner.originalDispositionDecision(
                disposition: .keep,
                uploadConfirmedFraction: 1.0
            ),
            .kept
        )
    }

    func testMakeUploadBatch() throws {
        let plan = try ArchiveExtractPlanner.plan(
            archiveName: "사진.zip",
            entries: [
                entry("앨범", isDirectory: true, size: 0, compressed: 0),
                entry("앨범/a.jpg", size: 300),
                entry("앨범/b.jpg", size: 200),
            ]
        )
        let batch = ArchiveExtractPlanner.makeUploadBatch(
            plan: plan,
            batchID: "batch-1",
            destinationParentID: "parent-1"
        )
        XCTAssertEqual(batch.id, "batch-1")
        XCTAssertEqual(batch.direction, .upload)
        XCTAssertEqual(batch.items.count, 2)
        XCTAssertEqual(batch.items.first?.relativePath, "앨범/a.jpg")
        XCTAssertEqual(batch.items.first?.name, "a.jpg")
        XCTAssertEqual(batch.items.first?.totalBytes, 300)
        XCTAssertEqual(batch.items.first?.destinationParentID, "parent-1")
        XCTAssertTrue(batch.items.allSatisfy { !$0.isDirectory })
    }

    func testEncryptedEntriesWarn() throws {
        let plan = try ArchiveExtractPlanner.plan(
            archiveName: "a.zip",
            entries: [entry("비밀.txt", isEncrypted: true)],
            options: ArchiveExtractOptions(wrapMode: .none)
        )
        XCTAssertTrue(plan.hasEncryptedEntries)
        XCTAssertTrue(plan.warnings.contains(where: { $0.contains("암호") }))
    }

    func testKoreanTitles() {
        XCTAssertEqual(ArchiveExtractPhase.receive.koreanTitle, "받는 중")
        XCTAssertEqual(ArchiveExtractPhase.extract.koreanTitle, "푸는 중")
        XCTAssertEqual(ArchiveExtractPhase.upload.koreanTitle, "올리는 중")
        XCTAssertEqual(ArchiveNameEncoding.cp949.koreanTitle, "한국어 (CP949)")
        XCTAssertEqual(ArchiveNameEncoding.shiftJIS.koreanTitle, "일본어 (Shift_JIS)")
    }
}

// MARK: - 비밀번호 금고

private actor InMemorySecretStore: SecretStoring {
    private var values: [String: String] = [:]

    func secret(forKey key: String) async throws -> String? {
        values[key]
    }

    func setSecret(_ secret: String?, forKey key: String) async throws {
        values[key] = secret
    }
}

final class ArchivePasswordVaultTests: XCTestCase {
    func testAddListRemoveLabelsOnly() async throws {
        let vault = ArchivePasswordVault(store: InMemorySecretStore())
        try await vault.add(label: "회사 자료", password: "secret-1")
        try await vault.add(label: "사진", password: "secret-2")
        let labels = try await vault.list()
        XCTAssertEqual(labels, ["회사 자료", "사진"])
        XCTAssertFalse(labels.joined().contains("secret"))

        // 같은 라벨은 교체됩니다.
        try await vault.add(label: "사진", password: "secret-3")
        let count = try await vault.count()
        XCTAssertEqual(count, 2)

        let removed = try await vault.remove(label: "회사 자료")
        XCTAssertTrue(removed)
        let removedAgain = try await vault.remove(label: "회사 자료")
        XCTAssertFalse(removedAgain)
        let remaining = try await vault.list()
        XCTAssertEqual(remaining, ["사진"])
    }

    func testVaultLimits() async throws {
        let vault = ArchivePasswordVault(store: InMemorySecretStore())
        await XCTAssertThrowsErrorAsync(try await vault.add(label: "  ", password: "x")) {
            XCTAssertEqual($0 as? ArchivePasswordVaultError, .emptyLabel)
        }
        await XCTAssertThrowsErrorAsync(
            try await vault.add(label: String(repeating: "가", count: 61), password: "x")
        ) {
            XCTAssertEqual($0 as? ArchivePasswordVaultError, .labelTooLong(maxLength: 60))
        }
        await XCTAssertThrowsErrorAsync(try await vault.add(label: "라벨", password: "")) {
            XCTAssertEqual($0 as? ArchivePasswordVaultError, .emptyPassword)
        }
        await XCTAssertThrowsErrorAsync(
            try await vault.add(label: "라벨", password: String(repeating: "a", count: 501))
        ) {
            XCTAssertEqual($0 as? ArchivePasswordVaultError, .passwordTooLong(maxLength: 500))
        }
        for index in 0 ..< ArchivePasswordVault.maximumCount {
            try await vault.add(label: "라벨\(index)", password: "pw\(index)")
        }
        await XCTAssertThrowsErrorAsync(try await vault.add(label: "넘침", password: "pw")) { error in
            XCTAssertEqual(
                error as? ArchivePasswordVaultError,
                .vaultFull(maxCount: ArchivePasswordVault.maximumCount)
            )
            XCTAssertFalse((error as? ArchivePasswordVaultError)?.koreanMessage.contains("pw") ?? true)
        }
        // 가득 차 있어도 기존 라벨 교체는 됩니다.
        try await vault.add(label: "라벨0", password: "new")
    }

    func testTrySavedPasswordsSequentially() async throws {
        let vault = ArchivePasswordVault(store: InMemorySecretStore())
        try await vault.add(label: "첫째", password: "wrong-1")
        try await vault.add(label: "둘째", password: "correct")
        try await vault.add(label: "셋째", password: "wrong-2")

        let recorder = AttemptRecorder()
        let label = try await vault.trySavedPasswords { password in
            await recorder.record(password)
            return password == "correct"
        }
        XCTAssertEqual(label, "둘째")
        let attempts = await recorder.attempts
        XCTAssertEqual(attempts, ["wrong-1", "correct"])

        let none = try await vault.trySavedPasswords { _ in false }
        XCTAssertNil(none)
    }

    func testCorruptedStoredData() async throws {
        let store = InMemorySecretStore()
        try await store.setSecret("JSON이 아님", forKey: ArchivePasswordVault.storageKey)
        let vault = ArchivePasswordVault(store: store)
        await XCTAssertThrowsErrorAsync(try await vault.list()) {
            XCTAssertEqual($0 as? ArchivePasswordVaultError, .corruptedData)
        }
    }
}

private actor AttemptRecorder {
    private(set) var attempts: [String] = []

    func record(_ password: String) {
        attempts.append(password)
    }
}

// MARK: - 무결성 검증

private struct StubVerifyProvider: IntegrityVerifyProviding {
    var observations: [VerifyObservation]

    func observations(level _: IntegrityVerifyLevel) async throws -> [VerifyObservation] {
        observations
    }
}

private struct ProgressVerifyProvider: IntegrityVerifyProgressReporting {
    var observations: [VerifyObservation]

    func observations(level _: IntegrityVerifyLevel) async throws -> [VerifyObservation] {
        observations
    }

    func observations(
        level _: IntegrityVerifyLevel,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [VerifyObservation] {
        progress(0.5)
        return observations
    }
}

private struct SlowVerifyProvider: IntegrityVerifyProviding {
    func observations(level _: IntegrityVerifyLevel) async throws -> [VerifyObservation] {
        try await Task.sleep(nanoseconds: 5_000_000_000)
        return []
    }
}

final class IntegrityVerifyTests: XCTestCase {
    func testSizeLevelVerdicts() async throws {
        let expected = [
            VerifyExpectation(path: "정상.txt", size: 100),
            VerifyExpectation(path: "다름.txt", size: 100),
            VerifyExpectation(path: "없음.txt", size: 100),
        ]
        let provider = StubVerifyProvider(observations: [
            VerifyObservation(path: "정상.txt", size: 100, md5: "aaa"),
            VerifyObservation(path: "다름.txt", size: 90),
            VerifyObservation(path: "예상외.txt", size: 10),
        ])
        let report = try await IntegrityVerifier.verify(
            level: .size,
            expected: expected,
            provider: provider
        )
        XCTAssertEqual(report.counts, VerifyCounts(ok: 1, missing: 1, mismatch: 1, error: 0, extra: 1))
        XCTAssertFalse(report.isClean)
        XCTAssertTrue(report.koreanSummary.contains("없음 1개"))
        XCTAssertTrue(report.exportText().contains("[다름] 다름.txt"))
    }

    func testQuickLevelMD5Rules() throws {
        let expected = [
            VerifyExpectation(path: "같음.txt", size: 10, md5: "ABC"),
            VerifyExpectation(path: "다름.txt", size: 10, md5: "abc"),
            VerifyExpectation(path: "기준없음.txt", size: 10),
            VerifyExpectation(path: "관찰없음.txt", size: 10, md5: "abc"),
        ]
        let report = try IntegrityVerifier.judge(
            level: .quick,
            expected: expected,
            observations: [
                VerifyObservation(path: "같음.txt", size: 10, md5: "abc"),
                VerifyObservation(path: "다름.txt", size: 10, md5: "def"),
                VerifyObservation(path: "기준없음.txt", size: 10),
                VerifyObservation(path: "관찰없음.txt", size: 10),
            ]
        )
        let verdicts = Dictionary(uniqueKeysWithValues: report.items.map { ($0.path, $0.verdict) })
        XCTAssertEqual(verdicts["같음.txt"], .ok)
        XCTAssertEqual(verdicts["다름.txt"], .mismatch)
        XCTAssertEqual(verdicts["기준없음.txt"], .ok)
        XCTAssertEqual(verdicts["관찰없음.txt"], .error)
    }

    func testDownloadLevelRules() throws {
        let expected = [
            VerifyExpectation(path: "정상.txt", size: 10, md5: "abc"),
            VerifyExpectation(path: "손상.txt", size: 10, md5: "abc"),
            VerifyExpectation(path: "미확인.txt", size: 10, md5: "abc"),
            VerifyExpectation(path: "기준없음.txt", size: 10),
        ]
        let report = try IntegrityVerifier.judge(
            level: .download,
            expected: expected,
            observations: [
                VerifyObservation(path: "정상.txt", size: 10, md5: "zzz", downloadedMD5: "abc"),
                VerifyObservation(path: "손상.txt", size: 10, downloadedMD5: "def"),
                VerifyObservation(path: "미확인.txt", size: 10, md5: "abc"),
                VerifyObservation(path: "기준없음.txt", size: 10, downloadedMD5: "abc"),
            ]
        )
        let verdicts = Dictionary(uniqueKeysWithValues: report.items.map { ($0.path, $0.verdict) })
        XCTAssertEqual(verdicts["정상.txt"], .ok)
        XCTAssertEqual(verdicts["손상.txt"], .mismatch)
        XCTAssertEqual(verdicts["미확인.txt"], .error)
        XCTAssertEqual(verdicts["기준없음.txt"], .error)
    }

    func testObservationErrorAndDuplicates() throws {
        let report = try IntegrityVerifier.judge(
            level: .size,
            expected: [
                VerifyExpectation(path: "오류.txt", size: 10),
                VerifyExpectation(path: "중복.txt", size: 10),
            ],
            observations: [
                VerifyObservation(path: "오류.txt", size: 0, errorMessage: "읽을 수 없습니다."),
                VerifyObservation(path: "중복.txt", size: 10),
                VerifyObservation(path: "중복.txt", size: 10),
            ]
        )
        XCTAssertEqual(report.counts.error, 2)
        XCTAssertEqual(report.items.first?.message, "읽을 수 없습니다.")
    }

    func testCleanReportAndProgress() async throws {
        let progressRecorder = VerifyProgressRecorder()
        let provider = ProgressVerifyProvider(observations: [
            VerifyObservation(path: "a.txt", size: 1, md5: "abc"),
        ])
        let report = try await IntegrityVerifier.verify(
            level: .quick,
            expected: [VerifyExpectation(path: "a.txt", size: 1, md5: "abc")],
            provider: provider,
            progress: { value in
                Task { await progressRecorder.record(value) }
            }
        )
        XCTAssertTrue(report.isClean)
        XCTAssertTrue(report.koreanSummary.contains("모두 정상"))
        // 제공자 진행률(0.5)과 최종 1.0이 전달됩니다.
        try await Task.sleep(nanoseconds: 50_000_000)
        let values = await progressRecorder.values
        XCTAssertTrue(values.contains(0.5))
        XCTAssertTrue(values.contains(1))
    }

    func testCancellationPropagates() async {
        let task = Task {
            try await IntegrityVerifier.verify(
                level: .download,
                expected: [VerifyExpectation(path: "a.txt", size: 1, md5: "abc")],
                provider: SlowVerifyProvider()
            )
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("취소되어야 합니다.")
        } catch is CancellationError {
            // 기대한 결과입니다.
        } catch {
            XCTFail("CancellationError가 아님: \(error)")
        }
    }
}

private actor VerifyProgressRecorder {
    private(set) var values: [Double] = []

    func record(_ value: Double) {
        values.append(value)
    }
}

// MARK: - MEGA 마이그레이션

final class MegaMigrationTests: XCTestCase {
    private func sampleItems() -> [MegaRemoteItem] {
        [
            MegaRemoteItem(id: "id-folder", name: "사진", isDirectory: true),
            MegaRemoteItem(id: "id-nested", name: "a.jpg", relativePath: "사진/a.jpg", size: 100),
            MegaRemoteItem(id: "id-root", name: "메모.txt", size: 10),
        ]
    }

    func testScopeFilteringAndDedupe() async {
        let queue = MegaMigrationQueue()
        let added = await queue.enqueue(
            sampleItems(),
            options: MegaMigrationOptions(scope: .foldersOnly)
        )
        XCTAssertEqual(added, 2)
        let again = await queue.enqueue(sampleItems(), options: MegaMigrationOptions(scope: .all))
        XCTAssertEqual(again, 1) // 루트 파일만 새로 들어갑니다.
        let state = await queue.state
        XCTAssertEqual(state, .running)

        let rootQueue = MegaMigrationQueue()
        let rootAdded = await rootQueue.enqueue(
            sampleItems(),
            options: MegaMigrationOptions(scope: .rootFilesOnly)
        )
        XCTAssertEqual(rootAdded, 1)
        let rootItems = await rootQueue.items
        XCTAssertEqual(rootItems.first?.remote.name, "메모.txt")
    }

    func testPauseResumeCancel() async {
        let queue = MegaMigrationQueue()
        await queue.enqueue(sampleItems())
        let next = await queue.nextWaitingItem()
        XCTAssertEqual(next?.id, "id-folder")
        let marked = await queue.markRunning(itemID: "id-folder")
        XCTAssertTrue(marked)

        await queue.pause()
        var state = await queue.state
        XCTAssertEqual(state, .paused)
        let pausedNext = await queue.nextWaitingItem()
        XCTAssertNil(pausedNext)
        var items = await queue.items
        XCTAssertEqual(items.first?.state, .waiting)
        XCTAssertEqual(items.first?.attemptCount, 1)

        await queue.resume()
        state = await queue.state
        XCTAssertEqual(state, .running)

        await queue.cancel()
        state = await queue.state
        XCTAssertEqual(state, .cancelled)
        items = await queue.items
        XCTAssertTrue(items.allSatisfy { $0.state == .cancelled })
    }

    func testQuotaWaitingAndResume() async {
        let queue = MegaMigrationQueue()
        await queue.enqueue(sampleItems())
        let retryAt = Date(timeIntervalSince1970: 2_000)
        await queue.markQuotaWaiting(until: retryAt)
        var state = await queue.state
        XCTAssertEqual(state, .waitingQuota)

        let early = await queue.resumeAfterQuota(now: Date(timeIntervalSince1970: 1_000))
        XCTAssertFalse(early)
        let resumed = await queue.resumeAfterQuota(now: retryAt)
        XCTAssertTrue(resumed)
        state = await queue.state
        XCTAssertEqual(state, .running)
        let quotaRetryAt = await queue.quotaRetryAt
        XCTAssertNil(quotaRetryAt)
    }

    func testFailureRetryAndCompletion() async {
        let queue = MegaMigrationQueue()
        await queue.enqueue(sampleItems())
        await queue.markRunning(itemID: "id-folder")
        await queue.markDone(itemID: "id-folder")
        await queue.markRunning(itemID: "id-nested")
        // 오류 메시지에 섞인 항목 ID는 제거됩니다.
        await queue.markFailed(itemID: "id-nested", message: "id-nested 전송에 실패했습니다.")
        await queue.markRunning(itemID: "id-root")
        await queue.markDone(itemID: "id-root")

        var state = await queue.state
        XCTAssertEqual(state, .failed)
        var items = await queue.items
        let failed = items.first(where: { $0.id == "id-nested" })
        XCTAssertEqual(failed?.errorMessage, "항목 전송에 실패했습니다.")

        let retried = await queue.retryFailed()
        XCTAssertEqual(retried, 1)
        state = await queue.state
        XCTAssertEqual(state, .running)
        await queue.markRunning(itemID: "id-nested")
        await queue.markDone(itemID: "id-nested")
        state = await queue.state
        XCTAssertEqual(state, .done)
        items = await queue.items
        XCTAssertEqual(items.first(where: { $0.id == "id-nested" })?.attemptCount, 2)
        let progress = await queue.progress
        XCTAssertEqual(progress, 1)
    }

    func testMakeTransferBatch() async {
        let queue = MegaMigrationQueue()
        await queue.enqueue(sampleItems())
        await queue.markRunning(itemID: "id-folder")
        await queue.markDone(itemID: "id-folder")
        let batch = await queue.makeTransferBatch(
            destinationParentID: "parent-1",
            batchID: "mega-batch"
        )
        XCTAssertEqual(batch.title, "MEGA 마이그레이션")
        XCTAssertEqual(batch.items.count, 2)
        XCTAssertEqual(batch.items.first?.relativePath, "사진/a.jpg")
        XCTAssertEqual(batch.items.first?.sourceReference, "id-nested")
        XCTAssertEqual(batch.items.first?.destinationParentID, "parent-1")
        XCTAssertEqual(batch.items.first?.totalBytes, 100)
    }

    func testSnapshotRoundTripAndRestore() async throws {
        let queue = MegaMigrationQueue()
        await queue.enqueue(sampleItems(), options: MegaMigrationOptions(scope: .all))
        await queue.markRunning(itemID: "id-folder")
        let snapshot = await queue.snapshot()
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(MegaMigrationSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot)

        let restored = MegaMigrationQueue(snapshot: decoded)
        let state = await restored.state
        XCTAssertEqual(state, .paused)
        let items = await restored.items
        XCTAssertEqual(items.first?.state, .waiting)
    }

    func testMockConnector() async throws {
        let queue = MegaMigrationQueue()
        let added = try await queue.enqueue(from: MockMegaConnector.sample())
        XCTAssertEqual(added, 3)

        let failing = MockMegaConnector(failureMessage: "MEGA에 연결할 수 없습니다.")
        do {
            _ = try await failing.listItems()
            XCTFail("실패해야 합니다.")
        } catch let error as MegaMigrationError {
            XCTAssertEqual(error.koreanMessage, "MEGA에 연결할 수 없습니다.")
        }
    }
}

// MARK: - 비동기 throw 단언 도우미

func XCTAssertThrowsErrorAsync(
    _ expression: @autoclosure () async throws -> some Any,
    _ errorHandler: (Error) -> Void = { _ in },
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("오류가 발생해야 합니다.", file: file, line: line)
    } catch {
        errorHandler(error)
    }
}

// swiftlint:enable type_body_length
