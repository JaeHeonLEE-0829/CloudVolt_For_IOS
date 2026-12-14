// swiftlint:disable type_body_length function_body_length
import Foundation
import VaultCore
import VaultCrypto
import XCTest

/// 전체 복호화 백업 계획·실행 엔진 테스트입니다.
final class DecryptedVaultBackupTests: XCTestCase {
    private let crypt = VaultCrypt(password: "backup-password", password2: "backup-salt")
    private var tempDirectory: URL!
    private var destination: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("decrypted-backup-tests-\(UUID().uuidString)")
        destination = tempDirectory.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(
            at: destination,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    private func makeEntry(
        id: String,
        path: String,
        plain: Data,
        provider: FakeCipherSourceProvider
    ) throws -> DecryptedBackupEntry {
        let cipher = try crypt.encrypt(plain)
        provider.store(id: id, cipher: cipher)
        return DecryptedBackupEntry(
            id: id,
            relativePath: path,
            isDirectory: false,
            plainBytes: Int64(plain.count),
            cipherBytes: Int64(cipher.count)
        )
    }

    func testPlanValidationAndSummary() throws {
        XCTAssertThrowsError(try DecryptedVaultBackupPlan.make(entries: [])) { error in
            XCTAssertEqual(error as? DecryptedBackupError, .emptyPlan)
        }
        XCTAssertThrowsError(
            try DecryptedVaultBackupPlan.make(entries: [
                DecryptedBackupEntry(id: "1", relativePath: "../탈출.txt", isDirectory: false),
            ])
        ) { error in
            XCTAssertEqual(error as? DecryptedBackupError, .unsafePath)
        }
        XCTAssertThrowsError(
            try DecryptedVaultBackupPlan.make(entries: [
                DecryptedBackupEntry(id: "1", relativePath: "사진/A.jpg", isDirectory: false),
                DecryptedBackupEntry(id: "2", relativePath: "사진/a.jpg", isDirectory: false),
            ])
        ) { error in
            XCTAssertEqual(error as? DecryptedBackupError, .duplicatePath)
        }

        let plan = try DecryptedVaultBackupPlan.make(entries: [
            DecryptedBackupEntry(
                id: "2", relativePath: "/사진/가족.jpg", isDirectory: false, plainBytes: 10
            ),
            DecryptedBackupEntry(id: "1", relativePath: "사진", isDirectory: true),
            DecryptedBackupEntry(
                id: "3", relativePath: "메모.txt", isDirectory: false, plainBytes: 5
            ),
        ])
        XCTAssertEqual(plan.fileCount, 2)
        XCTAssertEqual(plan.directoryCount, 1)
        XCTAssertEqual(plan.totalPlainBytes, 15)
        XCTAssertEqual(plan.summary, DecryptedBackupPlan(fileCount: 2, totalBytes: 15))
        XCTAssertEqual(plan.entries.first?.relativePath, "사진")
    }

    func testRunDecryptsWholeVaultWithNFCNamesAndManifest() async throws {
        let provider = FakeCipherSourceProvider()
        let nfdName = "한글 메모.txt".decomposedStringWithCanonicalMapping
        let entries = try [
            DecryptedBackupEntry(id: "dir-empty", relativePath: "빈 폴더", isDirectory: true),
            makeEntry(
                id: "file-1",
                path: "사진/가족사진.jpg",
                plain: Data(repeating: 0xAB, count: 70_000),
                provider: provider
            ),
            makeEntry(
                id: "file-2",
                path: nfdName,
                plain: Data("안녕하세요".utf8),
                provider: provider
            ),
            makeEntry(id: "file-3", path: "빈 파일.bin", plain: Data(), provider: provider),
        ]
        let plan = try DecryptedVaultBackupPlan.make(entries: entries)
        let engine = DecryptedVaultBackupEngine(crypt: crypt, sourceProvider: provider)
        let progressBox = ProgressBox()

        let result = try await engine.run(
            plan: plan,
            destinationDirectory: destination
        ) { progress in
            await progressBox.append(progress)
        }

        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.writtenFileCount, 3)
        XCTAssertEqual(result.writtenBytes, plan.totalPlainBytes)
        let photo = try Data(
            contentsOf: destination.appendingPathComponent("사진/가족사진.jpg")
        )
        XCTAssertEqual(photo, Data(repeating: 0xAB, count: 70_000))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("빈 폴더").path
            )
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("빈 파일.bin").path
            )
        )
        // 파일명은 NFD 입력이어도 NFC로 정규화해 기록합니다. 다만 macOS
        // FileManager는 디렉터리 항목을 NFD로 돌려줄 수 있어, 바이트를
        // 직접 비교하지 않고 NFC로 되돌린 뒤 비교합니다.
        let names = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        let memoName = names.first { $0.contains("메모") }
        XCTAssertEqual(
            memoName.map { Array($0.precomposedStringWithCanonicalMapping.utf8) },
            Array("한글 메모.txt".precomposedStringWithCanonicalMapping.utf8)
        )
        // 매니페스트에는 Drive ID가 남지 않습니다.
        XCTAssertEqual(
            result.manifestRelativePath,
            DecryptedVaultBackupEngine.manifestFileName
        )
        let manifest = try String(
            contentsOf: destination.appendingPathComponent(
                DecryptedVaultBackupEngine.manifestFileName
            ),
            encoding: .utf8
        )
        XCTAssertFalse(manifest.contains("file-1"))
        XCTAssertTrue(manifest.contains("가족사진.jpg"))

        let progresses = await progressBox.values
        XCTAssertEqual(progresses.last?.fraction, 1)
        XCTAssertEqual(progresses.last?.completedFileCount, 3)
        let fractions = progresses.map(\.fraction)
        XCTAssertEqual(fractions, fractions.sorted())
    }

    func testConflictPolicies() async throws {
        let provider = FakeCipherSourceProvider()
        let entry = try makeEntry(
            id: "file-1",
            path: "메모.txt",
            plain: Data("새 내용".utf8),
            provider: provider
        )
        let plan = try DecryptedVaultBackupPlan.make(entries: [entry])
        let engine = DecryptedVaultBackupEngine(crypt: crypt, sourceProvider: provider)
        let existingURL = destination.appendingPathComponent("메모.txt")
        try Data("기존 내용".utf8).write(to: existingURL)

        // 건너뛰기: 기존 파일 유지
        var result = try await engine.run(
            plan: plan,
            destinationDirectory: destination,
            conflictPolicy: .skip,
            writeManifest: false
        )
        XCTAssertEqual(result.skippedFileCount, 1)
        XCTAssertEqual(try String(contentsOf: existingURL, encoding: .utf8), "기존 내용")

        // 둘 다 유지: (2) 이름으로 저장
        result = try await engine.run(
            plan: plan,
            destinationDirectory: destination,
            conflictPolicy: .keepBoth,
            writeManifest: false
        )
        XCTAssertEqual(result.writtenFileCount, 1)
        let keptURL = destination.appendingPathComponent("메모 (2).txt")
        XCTAssertEqual(try String(contentsOf: keptURL, encoding: .utf8), "새 내용")
        XCTAssertEqual(try String(contentsOf: existingURL, encoding: .utf8), "기존 내용")

        // 덮어쓰기: 기존 파일 교체
        result = try await engine.run(
            plan: plan,
            destinationDirectory: destination,
            conflictPolicy: .replace,
            writeManifest: false
        )
        XCTAssertEqual(result.writtenFileCount, 1)
        XCTAssertEqual(try String(contentsOf: existingURL, encoding: .utf8), "새 내용")
    }

    func testFailureContinuesAndReportsKoreanMessage() async throws {
        let provider = FakeCipherSourceProvider()
        provider.failingIDs = ["file-bad"]
        let entries = try [
            makeEntry(
                id: "file-bad", path: "깨진.txt", plain: Data("x".utf8), provider: provider
            ),
            makeEntry(
                id: "file-good", path: "정상.txt", plain: Data("y".utf8), provider: provider
            ),
        ]
        let plan = try DecryptedVaultBackupPlan.make(entries: entries)
        let engine = DecryptedVaultBackupEngine(crypt: crypt, sourceProvider: provider)

        let result = try await engine.run(
            plan: plan,
            destinationDirectory: destination,
            writeManifest: false
        )
        XCTAssertFalse(result.isComplete)
        XCTAssertEqual(result.writtenFileCount, 1)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(result.failures.first?.relativePath, "깨진.txt")
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("정상.txt").path
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("깨진.txt").path
            )
        )
    }

    func testInsufficientFreeSpaceBlocksRun() async throws {
        let provider = FakeCipherSourceProvider()
        let entry = try makeEntry(
            id: "file-1",
            path: "큰 파일.bin",
            plain: Data(repeating: 1, count: 1_000),
            provider: provider
        )
        let plan = try DecryptedVaultBackupPlan.make(entries: [entry])
        let engine = DecryptedVaultBackupEngine(
            crypt: crypt,
            sourceProvider: provider,
            freeBytesProvider: { _ in 10 }
        )
        do {
            _ = try await engine.run(plan: plan, destinationDirectory: destination)
            XCTFail("여유 공간 부족 오류가 나야 합니다")
        } catch let error as DecryptedBackupError {
            XCTAssertEqual(
                error,
                .insufficientFreeSpace(neededBytes: 1_000, availableBytes: 10)
            )
        }
    }

    func testServiceCancellationLeavesNoPartialFile() async throws {
        let provider = FakeCipherSourceProvider()
        provider.slowIDs = ["file-slow"]
        let entry = try makeEntry(
            id: "file-slow",
            path: "느린 파일.bin",
            plain: Data(repeating: 7, count: 10_000),
            provider: provider
        )
        let engine = DecryptedVaultBackupEngine(crypt: crypt, sourceProvider: provider)
        let service = DecryptedVaultBackupService(
            engine: engine,
            listing: StaticDecryptedBackupListing(entries: [entry])
        )
        let destination = try XCTUnwrap(destination)
        let runTask = Task {
            try await service.run(destinationDirectory: destination)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        await service.cancel()
        let result = try await runTask.value

        XCTAssertTrue(result.wasCancelled)
        XCTAssertEqual(result.writtenFileCount, 0)
        let names = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertFalse(names.contains("느린 파일.bin"))
        XCTAssertFalse(names.contains { $0.hasSuffix(".partial") })
        let isRunning = await service.isRunning
        XCTAssertFalse(isRunning)
    }

    func testServicePlanFromBrowserItems() async throws {
        let provider = FakeCipherSourceProvider()
        let engine = DecryptedVaultBackupEngine(crypt: crypt, sourceProvider: provider)
        let service = DecryptedVaultBackupService(
            engine: engine,
            listing: StaticDecryptedBackupListing(items: [
                VaultBrowserItem(
                    id: "1", name: "사진", isDirectory: true, path: "/사진"
                ),
                VaultBrowserItem(
                    id: "2", name: "a.jpg", isDirectory: false, size: 42, path: "/사진/a.jpg"
                ),
            ])
        )
        let plan = try await service.plan()
        XCTAssertEqual(plan.fileCount, 1)
        XCTAssertEqual(plan.totalPlainBytes, 42)
        XCTAssertEqual(plan.entries.last?.relativePath, "사진/a.jpg")
    }
}

/// 암호문을 메모리에서 돌려주는 가짜 원본 제공자입니다.
private final class FakeCipherSourceProvider: DecryptedBackupCipherSourceProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var ciphers: [String: Data] = [:]
    var failingIDs: Set<String> = []
    var slowIDs: Set<String> = []

    func store(id: String, cipher: Data) {
        lock.withLock { ciphers[id] = cipher }
    }

    func cipherSource(
        for entry: DecryptedBackupEntry
    ) async throws -> DecryptedBackupCipherSource {
        if failingIDs.contains(entry.id) {
            throw DecryptedBackupError.sourceSizeUnavailable
        }
        let cipher = lock.withLock { ciphers[entry.id] } ?? Data()
        let source: any TransferChunkSource = slowIDs.contains(entry.id)
            ? SlowChunkSource(data: cipher)
            : MemoryChunkSource(data: cipher)
        return DecryptedBackupCipherSource(
            source: source,
            cipherBytes: Int64(cipher.count)
        )
    }
}

/// 읽기마다 잠시 멈춰 취소 시점을 만드는 원본입니다.
private struct SlowChunkSource: TransferChunkSource {
    var data: Data

    var totalBytes: Int64 {
        Int64(data.count)
    }

    func read(offset: Int64, length: Int) async throws -> Data {
        try await Task.sleep(nanoseconds: 500_000_000)
        return try await MemoryChunkSource(data: data).read(offset: offset, length: length)
    }
}

private actor ProgressBox {
    private(set) var values: [DecryptedBackupProgress] = []

    func append(_ progress: DecryptedBackupProgress) {
        values.append(progress)
    }
}

// swiftlint:enable type_body_length function_body_length
