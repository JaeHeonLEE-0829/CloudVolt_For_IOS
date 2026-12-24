// swiftlint:disable type_body_length
import DriveClient
import Foundation
@testable import VaultCore
import VaultCrypto
import XCTest

private struct StubTokenProvider: DriveAccessTokenProviding {
    func accessToken() async throws -> String {
        "dummy-token"
    }
}

/// 여러 작업에서 함께 쓰는 값입니다.
private final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        lock.withLock { stored }
    }

    @discardableResult
    func update<Output>(_ body: (inout Value) -> Output) -> Output {
        lock.withLock { body(&stored) }
    }
}

final class ShareDirectUploaderTests: XCTestCase {
    private static let crypt = VaultCrypt(password: "share-direct-test", password2: "share-direct-test-2")
    private let drive = FakeDrive()
    private var directory = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        drive.add(DriveFile(id: "vault", name: "vault", mimeType: DriveFile.folderMimeType, parents: ["root"]))
        try addRemote("photos", name: "사진", parent: "vault", isFolder: true)
        try addRemote("trip", name: "Trip", parent: "photos", isFolder: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private var queue: ShareUploadQueue {
        ShareUploadQueue(directory: directory.appendingPathComponent("queue"))
    }

    private var provider: VaultDriveFileProvider {
        VaultDriveFileProvider(
            drive: DriveClient(tokenProvider: StubTokenProvider(), transport: drive),
            crypt: Self.crypt,
            vaultFolderName: "vault"
        )
    }

    private var uploader: ShareDirectUploader {
        ShareDirectUploader(provider: provider, queue: queue)
    }

    private func addRemote(_ id: String, name: String, parent: String, isFolder: Bool = false) throws {
        try drive.add(DriveFile(
            id: id,
            name: Self.crypt.encryptName(name),
            mimeType: isFolder ? DriveFile.folderMimeType : "application/octet-stream",
            parents: [parent]
        ))
    }

    private func enqueue(
        _ name: String,
        _ data: Data = Data("내용".utf8),
        folder: String = "사진",
        now: Date = Date(),
        claimed: Bool = true
    ) throws -> SharedItemRecord {
        let url = directory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return try queue.enqueue(
            movingFileAt: url,
            fileName: name,
            targetFolderPath: folder,
            now: now,
            claimed: claimed
        )
    }

    /// 폴더에 올라간 파일의 해독한 이름과 내용입니다.
    private func uploaded(in parent: String) throws -> [(name: String, data: Data)] {
        try drive.all.filter { $0.parents == [parent] && !$0.isFolder }.map {
            try (Self.crypt.decryptName($0.name), Self.crypt.decrypt(drive.data($0.id) ?? Data()))
        }
    }

    private func queueFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("queue").path)
    }

    // MARK: - 올리기

    func testUploadsEncryptedContentsAndEmptiesQueue() async throws {
        let big = Data((0 ..< 5_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let nfd = "가족 사진.jpg".decomposedStringWithCanonicalMapping
        let records = try [enqueue("영상.mov", big), enqueue("빈 파일.txt", Data()), enqueue(nfd)]
        let reported = Box<[Double]>([])

        let result = await uploader.upload(records) { value in reported.update { $0.append(value) } }

        XCTAssertNil(result.error)
        XCTAssertEqual(result.uploadedCount, 3)
        XCTAssertEqual(result.remainingCount, 0)
        XCTAssertEqual(result.folderPath, "사진")
        let files = try Dictionary(uniqueKeysWithValues: uploaded(in: "photos").map { ($0.name, $0.data) })
        XCTAssertEqual(files, ["영상.mov": big, "빈 파일.txt": Data(), "가족 사진.jpg": Data("내용".utf8)])
        XCTAssertEqual(try queueFiles(), [])
        XCTAssertEqual(reported.value, reported.value.sorted())
        XCTAssertEqual(reported.value.last, 1)
    }

    func testNeverReusesExistingName() async throws {
        try addRemote("old", name: "A.jpg", parent: "photos")
        let result = try await uploader.upload([enqueue("a.jpg"), enqueue("a.jpg")]) { _ in }
        XCTAssertEqual(result.uploadedCount, 2)
        XCTAssertEqual(
            try Set(drive.all.filter { $0.parents == ["photos"] && !$0.isFolder }.map { try Self.crypt.decryptName($0.name) }),
            ["A.jpg", "a (1).jpg", "a (2).jpg"]
        )
        XCTAssertNil(drive.data("old"))
    }

    func testFindsFolderByPath() async throws {
        let provider = provider
        for (path, id) in [("", "vault"), ("/", "vault"), ("사진/Trip", "trip"), ("/사진/trip/", "trip"), ("사진/없음", nil)] {
            let found = try await provider.folderID(path: path)
            XCTAssertEqual(found, id)
        }
        try addRemote("file", name: "파일", parent: "vault")
        let notFolder = try await provider.folderID(path: "파일")
        XCTAssertNil(notFolder)
    }

    func testMissingFolderFallsBackToRoot() async throws {
        let result = try await uploader.upload([enqueue("a.jpg", folder: "지운 폴더/안쪽")]) { _ in }
        XCTAssertNil(result.error)
        XCTAssertEqual(result.folderPath, "")
        XCTAssertEqual(try uploaded(in: "vault").map(\.name), ["a.jpg"])
    }

    func testMissingVaultKeepsEverythingInQueue() async throws {
        drive.add(DriveFile(id: "vault", name: "other", mimeType: DriveFile.folderMimeType, parents: ["root"]))
        let record = try enqueue("a.jpg")
        let result = await uploader.upload([record]) { _ in }
        XCTAssertEqual(result.error as? VaultFileProviderError, .vaultFolderNotFound)
        XCTAssertEqual(result.remainingCount, 1)
        XCTAssertEqual(try queue.unclaimed(), [record])
    }

    // MARK: - 실패·취소

    func testOneFailureStaysInQueueAndOthersContinue() async throws {
        let bad = try Self.crypt.encryptName("b.jpg")
        drive.beforeUpload = { $0 == bad ? 400 : nil }
        let records = try (0 ..< 5).map { try enqueue(["a", "b", "c", "d", "e"][$0] + ".jpg") }
        let result = await uploader.upload(records) { _ in }
        XCTAssertEqual(result.uploadedCount, 4)
        XCTAssertEqual(result.remainingCount, 1)
        XCTAssertEqual(result.error as? DriveError, .unexpectedStatus(statusCode: 400))
        XCTAssertEqual(try queue.unclaimed(), [records[1]])
        XCTAssertEqual(try Data(contentsOf: queue.stagedFileURL(for: records[1])), Data("내용".utf8))
    }

    func testExpiredLoginStopsStartingNewUploads() async throws {
        let attempts = Box(0)
        drive.beforeUpload = { _ in
            attempts.update { $0 += 1 }
            return 401
        }
        let records = try (0 ..< 20).map { try enqueue("\($0).jpg") }
        let result = await uploader.upload(records) { _ in }
        XCTAssertEqual(result.error as? DriveError, .unauthorized)
        XCTAssertEqual(result.uploadedCount, 0)
        XCTAssertLessThanOrEqual(attempts.value, 3)
        XCTAssertEqual(try queue.unclaimed().count, 20)
    }

    func testCancellingStopsQuicklyAndReleasesClaims() async throws {
        let started = expectation(description: "올리기 시작")
        started.assertForOverFulfill = false
        drive.beforeUpload = { _ in
            started.fulfill()
            try await Task.sleep(for: .seconds(30))
            return nil
        }
        let records = try (0 ..< 5).map { try enqueue("\($0).jpg") }
        let uploader = uploader
        let task = Task { await uploader.upload(records) { _ in } }
        await fulfillment(of: [started], timeout: 10)
        let cancelledAt = Date()
        task.cancel()
        let result = await task.value
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 20)
        XCTAssertTrue(result.error is CancellationError)
        XCTAssertEqual(result.uploadedCount, 0)
        XCTAssertEqual(try queue.unclaimed().count, 5)
        for record in records {
            XCTAssertNoThrow(try queue.stagedFileURL(for: record))
        }
    }

    // MARK: - 점유

    func testClaimExpiresRenewsAndIgnoresFarFuture() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let record = try enqueue("a.jpg", now: now)
        let free = try enqueue("b.jpg", now: now.addingTimeInterval(1), claimed: false)
        XCTAssertEqual(try queue.unclaimed(now: now), [free])
        XCTAssertFalse(queue.renewClaim(id: free.id, now: now))

        XCTAssertTrue(queue.renewClaim(id: record.id, now: now.addingTimeInterval(50)))
        XCTAssertEqual(try queue.unclaimed(now: now.addingTimeInterval(100)), [free])
        XCTAssertEqual(try queue.unclaimed(now: now.addingTimeInterval(111)), [record, free])
        XCTAssertFalse(queue.renewClaim(id: record.id, now: now.addingTimeInterval(111)))
        // 시계를 뒤로 돌려 점유가 먼 미래가 된 경우입니다.
        XCTAssertEqual(try queue.unclaimed(now: now.addingTimeInterval(-3_600)), [record, free])

        queue.releaseClaim(id: record.id)
        XCTAssertFalse(queue.renewClaim(id: record.id, now: now.addingTimeInterval(50)))
        XCTAssertEqual(try queue.pending(), [record, free])
    }

    func testClaimIgnoresPathsOutsideQueue() throws {
        _ = try enqueue("a.jpg")
        let outside = directory.appendingPathComponent("x.claim")
        try Data().write(to: outside)
        try Data().write(to: directory.appendingPathComponent("x.json"))
        XCTAssertFalse(queue.renewClaim(id: "../x"))
        queue.releaseClaim(id: "../x")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    func testExpiredClaimIsLeftToApp() async throws {
        let expired = try enqueue("a.jpg", now: Date().addingTimeInterval(-120))
        let live = try enqueue("b.jpg")
        let result = await uploader.upload([expired, live]) { _ in }
        XCTAssertEqual(result.uploadedCount, 1)
        XCTAssertEqual(result.remainingCount, 1)
        XCTAssertEqual(try uploaded(in: "photos").map(\.name), ["b.jpg"])
        XCTAssertEqual(try queue.pending(), [expired])
    }

    func testLosingClaimCancelsOnlyThatUpload() async throws {
        let lost = try enqueue("a.jpg")
        let kept = try enqueue("b.jpg")
        let lostName = try Self.crypt.encryptName("a.jpg")
        let queue = queue
        drive.beforeUpload = { name in
            if name == lostName {
                queue.releaseClaim(id: lost.id)
                try await Task.sleep(for: .seconds(30))
            }
            return nil
        }
        var uploader = uploader
        uploader.renewInterval = .milliseconds(50)
        let start = Date()
        let result = await uploader.upload([lost, kept]) { _ in }
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.uploadedCount, 1)
        XCTAssertEqual(try uploaded(in: "photos").map(\.name), ["b.jpg"])
        XCTAssertEqual(try queue.pending(), [lost])
    }

    func testSlowUploadKeepsRenewingWaitingItems() async throws {
        let records = try (0 ..< 4).map { try enqueue("\($0).jpg") }
        let queue = queue
        let claims = directory.appendingPathComponent("queue")
        let missed = Box(0)
        drive.beforeUpload = { _ in
            // 30초가 지난 것처럼 만들고, 진행이 없는 동안에도 기다리는 항목까지 갱신되는지 봅니다.
            for record in try queue.pending() {
                try? FileManager.default.setAttributes(
                    [.modificationDate: Date().addingTimeInterval(-30)],
                    ofItemAtPath: claims.appendingPathComponent("\(record.id).claim").path
                )
            }
            for _ in 0 ..< 200 {
                if try queue.unclaimed(now: Date().addingTimeInterval(35)).isEmpty {
                    return nil
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            missed.update { $0 += 1 }
            return nil
        }
        var uploader = uploader
        uploader.renewInterval = .milliseconds(50)
        let result = await uploader.upload(records) { _ in }
        XCTAssertEqual(result.uploadedCount, 4)
        XCTAssertEqual(missed.value, 0)
    }

    // MARK: - 스트레스

    func testHundredFilesKeepEveryNameAndContent() async throws {
        let records = try (0 ..< 100).map { index in
            // 절반은 이름이 모두 같습니다.
            try enqueue(index.isMultiple(of: 2) ? "image.jpg" : "사진 \(index).jpg", Data("내용 \(index)".utf8))
        }
        let result = await uploader.upload(records) { _ in }
        XCTAssertNil(result.error)
        XCTAssertEqual(result.uploadedCount, 100)
        let files = try uploaded(in: "photos")
        let expected = (0 ..< 50).flatMap { index in
            [index == 0 ? "image.jpg" : "image (\(index)).jpg", "사진 \(index * 2 + 1).jpg"]
        }
        XCTAssertEqual(files.count, 100)
        XCTAssertEqual(Set(files.map(\.name)), Set(expected))
        XCTAssertEqual(Set(files.map(\.data)), Set((0 ..< 100).map { Data("내용 \($0)".utf8) }))
        XCTAssertEqual(try queueFiles(), [])
    }

    func testAppAndExtensionNeverTakeSameRecord() async throws {
        let bad = try Set((0 ..< 60).filter { $0.isMultiple(of: 7) }.map { try Self.crypt.encryptName("\($0).jpg") })
        drive.beforeUpload = { name in
            try await Task.sleep(for: .milliseconds(2))
            return bad.contains(name) ? 400 : nil
        }
        let queue = queue
        let finished = Box(false)
        let taken = Box<[String]>([])
        let app = Task {
            while true {
                let isLast = finished.value
                for record in try queue.unclaimed() {
                    _ = try queue.stagedFileURL(for: record)
                    taken.update { $0.append(record.fileName) }
                    try queue.markHandedOff(id: record.id)
                }
                if isLast {
                    return
                }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        let records = try (0 ..< 60).map { try enqueue("\($0).jpg") }
        let result = await uploader.upload(records) { _ in }
        finished.update { $0 = true }
        try await app.value

        let direct = try uploaded(in: "photos").map(\.name)
        XCTAssertEqual(direct.count, result.uploadedCount)
        XCTAssertEqual(taken.value.count, result.remainingCount)
        XCTAssertEqual(result.remainingCount, bad.count)
        XCTAssertEqual((direct + taken.value).sorted(), records.map(\.fileName).sorted())
        XCTAssertEqual(try queueFiles(), [])
    }
}

// swiftlint:enable type_body_length
