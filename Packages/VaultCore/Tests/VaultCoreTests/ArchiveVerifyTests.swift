// swiftlint:disable type_body_length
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

    func testCompressionBombLimits() throws {
        // 합계로 판단하고, 합계가 Int64를 넘어도 같은 이유로 거절합니다.
        for size in [600, Int64.max] {
            XCTAssertThrowsError(
                try ArchiveExtractPlanner.plan(
                    archiveName: "a.zip",
                    entries: [entry("a.bin", size: size, compressed: 500), entry("b.bin", size: size, compressed: 500)],
                    options: ArchiveExtractOptions(maxExpandedBytes: 1_000)
                )
            ) { error in
                XCTAssertEqual(error as? ArchiveExtractError, .expandedSizeLimitExceeded(limitBytes: 1_000))
            }
        }
        // 로그나 빈 이미지처럼 아주 잘 줄어드는 정상 파일은 풀 수 있어야 합니다.
        let plan = try ArchiveExtractPlanner.plan(
            archiveName: "a.zip",
            entries: [entry("기록.log", size: 1_000_000, compressed: 1_000)]
        )
        XCTAssertEqual(plan.totalExpandedBytes, 1_000_000)
        // 단위 표기는 기기 언어에 따라 달라 숫자까지만 봅니다.
        let message = ArchiveExtractError.expandedSizeLimitExceeded(limitBytes: 2 * 1_024 * 1_024 * 1_024).koreanMessage
        XCTAssertTrue(message.hasPrefix("풀면 2"), message)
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
                entry("앨범/여름/b.jpg", size: 200),
                entry("앨범/빈 폴더/", isDirectory: true, size: 0, compressed: 0),
            ],
            options: ArchiveExtractOptions(conflictPolicy: .keepBoth),
            existingNames: ["앨범"]
        )
        XCTAssertEqual(plan.folderPaths, ["앨범 (1)", "앨범 (1)/여름", "앨범 (1)/빈 폴더"])

        let staged = [
            "앨범 (1)/a.jpg": StagedUploadFile(name: "a.jpg", reference: "ref-a", byteCount: 300),
            "앨범 (1)/여름/b.jpg": StagedUploadFile(name: "b.jpg", reference: "ref-b", byteCount: 200),
        ]
        let batch = try ArchiveExtractPlanner.makeUploadBatch(
            plan: plan,
            folderPath: "/여행",
            stagedFiles: staged,
            folderIDs: ["": "root", "앨범 (1)": "album", "앨범 (1)/여름": "summer"]
        )
        XCTAssertEqual(batch.direction, .upload)
        XCTAssertEqual(batch.destinationDisplay, "보관함 › 여행")
        XCTAssertEqual(batch.uploadFolderPath, "/여행")
        XCTAssertEqual(batch.items.map(\.name), ["a.jpg", "b.jpg"])
        XCTAssertEqual(batch.items.map(\.sourceReference), ["ref-a", "ref-b"])
        XCTAssertEqual(batch.items.map(\.destinationParentID), ["album", "summer"])
        XCTAssertEqual(batch.items.map(\.totalBytes), [300, 200])

        // 폴더를 못 만든 파일을 Drive 맨 위에 올리면 안 됩니다.
        XCTAssertThrowsError(
            try ArchiveExtractPlanner.makeUploadBatch(
                plan: plan,
                folderPath: "/여행",
                stagedFiles: staged,
                folderIDs: ["": "root", "앨범 (1)": "album"]
            )
        ) { error in
            XCTAssertEqual(error as? ArchiveExtractError, .uploadNotPrepared)
        }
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
        XCTAssertEqual(labels, ["사진", "회사 자료"])
        XCTAssertFalse(labels.joined().contains("secret"))

        // 같은 라벨로는 저장된 비밀번호를 덮어쓰지 않습니다.
        await XCTAssertThrowsErrorAsync(try await vault.add(label: "사진", password: "secret-3")) {
            XCTAssertEqual($0 as? ArchivePasswordVaultError, .duplicateLabel)
        }
        await XCTAssertThrowsErrorAsync(try await vault.rename(label: "회사 자료", to: " 사진 ")) {
            XCTAssertEqual($0 as? ArchivePasswordVaultError, .duplicateLabel)
        }
        let kept = try await vault.password(label: "사진")
        XCTAssertEqual(kept, "secret-2")

        try await vault.rename(label: "사진", to: "여행 사진")
        try await vault.rename(label: "여행 사진", to: "사진")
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
        // 가득 차 있어도 이름은 바꿀 수 있습니다.
        try await vault.rename(label: "라벨0", to: "새 라벨")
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
        XCTAssertEqual(attempts, ["wrong-2", "correct"])
        // 맞은 비밀번호를 다음에는 먼저 시도합니다.
        let labels = try await vault.list()
        XCTAssertEqual(labels, ["둘째", "셋째", "첫째"])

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
