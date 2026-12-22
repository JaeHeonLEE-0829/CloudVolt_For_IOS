import DriveClient
import Foundation
@testable import VaultCore
import VaultCrypto
import XCTest

private struct UploadTokenProvider: DriveAccessTokenProviding {
    func accessToken() async throws -> String {
        "dummy-token"
    }
}

/// 올린 파일 하나를 기억하고 목록 조회에 돌려주는 가짜 Drive입니다.
private final class UploadTransport: DriveHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var methods: [String] = []
    private var uploaded = Data()
    var listBody = #"{"files":[]}"#
    var uploadedMD5: String?

    var recordedMethods: [String] {
        lock.withLock { methods }
    }

    var uploadedData: Data {
        lock.withLock { uploaded }
    }

    func send(_ request: DriveHTTPRequest) async throws -> DriveHTTPResponse {
        lock.withLock { methods.append(request.method) }
        switch request.method {
        case "POST":
            return DriveHTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/session"])
        case "PUT":
            lock.withLock { uploaded.append(request.body ?? Data()) }
            let md5 = uploadedMD5.map { #","md5Checksum":"\#($0)""# } ?? ""
            let json = #"{"id":"new-file","name":"enc","mimeType":"application/octet-stream"\#(md5)}"#
            return DriveHTTPResponse(statusCode: 200, body: Data(json.utf8))
        case "PATCH":
            let json = #"{"id":"new-file","name":"enc","mimeType":"application/octet-stream","trashed":true}"#
            return DriveHTTPResponse(statusCode: 200, body: Data(json.utf8))
        default:
            return DriveHTTPResponse(statusCode: 200, body: Data(listBody.utf8))
        }
    }
}

final class VaultUploadTests: XCTestCase {
    private let crypt = VaultCrypt(password: "upload-test", password2: "upload-test-2")
    private var directory = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func stagedItem(_ data: Data) throws -> TransferItem {
        let original = directory.appendingPathComponent("원본.txt")
        try data.write(to: original)
        let staged = try StagedUploadFile.stage(
            original,
            in: directory.appendingPathComponent("staging"),
            move: false
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        return VaultUploadPlanner.batch(files: [staged], folderPath: "/", folderID: "parent", existingNames: []).items[0]
    }

    private func executor(_ transport: UploadTransport) -> VaultTransferExecutor {
        VaultTransferExecutor(
            client: DriveClient(tokenProvider: UploadTokenProvider(), transport: transport),
            crypt: crypt,
            uploadStagingDirectory: directory.appendingPathComponent("staging")
        )
    }

    private func stagedExists(_ item: TransferItem) -> Bool {
        FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("staging").appendingPathComponent(item.sourceReference).path
        )
    }

    func testBatchNeverReusesExistingNames() {
        let files = [
            StagedUploadFile(name: "a.txt", reference: "1", byteCount: 1),
            StagedUploadFile(name: "a.txt", reference: "2", byteCount: 2),
            StagedUploadFile(name: "b.txt", reference: "3", byteCount: 3),
        ]
        let batch = VaultUploadPlanner.batch(
            files: files,
            folderPath: "/사진/여행",
            folderID: "parent",
            existingNames: ["A.txt"]
        )
        XCTAssertEqual(batch.items.map(\.name), ["a (1).txt", "a (2).txt", "b.txt"])
        XCTAssertEqual(batch.destinationDisplay, "보관함 › 사진 › 여행")
        XCTAssertTrue(batch.items.allSatisfy { $0.destinationParentID == "parent" && $0.direction == .upload })
    }

    func testUploadFolderPathOpensNewAndOldRecords() {
        func batch(_ folderPath: String) -> TransferBatch {
            VaultUploadPlanner.batch(files: [], folderPath: folderPath, folderID: "parent", existingNames: [])
        }
        for path in ["/", "/사진/여행"] {
            var record = batch(path)
            XCTAssertEqual(record.uploadFolderPath, path)
            record.destinationPath = nil
            XCTAssertEqual(record.uploadFolderPath, path, "경로가 없는 옛 기록")
        }
        XCTAssertEqual(batch("/가 › 나").uploadFolderPath, "/가 › 나")
        XCTAssertNil(TransferBatch(direction: .download, title: "받기").uploadFolderPath)
    }

    func testMovingBatchesSkipStoppedOnes() {
        let states: [TransferBatchState] = [
            .scanning, .asking, .waiting, .running, .paused, .offline, .waitingQuota, .done, .failed, .cancelled,
        ]
        let snapshot = TransferQueueSnapshot(
            batches: states.map { TransferBatch(direction: .upload, title: "", state: $0) }
        )
        XCTAssertEqual(snapshot.movingBatches.map(\.state), [.waiting, .running, .offline, .waitingQuota])
    }

    func testUploadRemovesStagedCopyAfterSuccess() async throws {
        let plain = Data("올릴 내용".utf8)
        let transport = UploadTransport()
        let item = try stagedItem(plain)
        XCTAssertTrue(stagedExists(item))
        try await executor(transport).transfer(item: item) { _ in }
        XCTAssertEqual(try crypt.decrypt(transport.uploadedData), plain)
        XCTAssertFalse(stagedExists(item))
        XCTAssertEqual(transport.recordedMethods, ["POST", "PUT"])
    }

    func testRetryDoesNotUploadTwiceWhenFileIsAlreadyThere() async throws {
        let plain = Data("올릴 내용".utf8)
        var item = try stagedItem(plain)
        item.attemptCount = 2
        let name = try crypt.encryptName(item.name)
        let size = VaultCrypt.cipherSize(plainSize: plain.count)
        func list(createdTime: String) -> String {
            #"{"files":[{"id":"x","name":"\#(name)","mimeType":"application/octet-stream","#
                + #""size":"\#(size)","createdTime":"\#(createdTime)"}]}"#
        }
        // 큐에 넣기 전부터 있던 파일이면 새로 올립니다.
        let older = UploadTransport()
        older.listBody = list(createdTime: "2020-01-01T00:00:00.000Z")
        var copy = item
        copy.sourceReference = "copy"
        let staging = directory.appendingPathComponent("staging")
        try plain.write(to: staging.appendingPathComponent("copy"))
        try await executor(older).transfer(item: copy) { _ in }
        XCTAssertTrue(older.recordedMethods.contains("PUT"))

        let uploaded = UploadTransport()
        uploaded.listBody = list(createdTime: "2999-01-01T00:00:00.000Z")
        try await executor(uploaded).transfer(item: item) { _ in }
        XCTAssertEqual(uploaded.recordedMethods, ["GET"])
        XCTAssertFalse(stagedExists(item))
    }

    #if canImport(CryptoKit)
        func testChecksumMismatchTrashesUploadAndKeepsStagedCopy() async throws {
            let transport = UploadTransport()
            transport.uploadedMD5 = "00000000000000000000000000000000"
            let item = try stagedItem(Data("올릴 내용".utf8))
            do {
                try await executor(transport).transfer(item: item) { _ in }
                XCTFail("체크섬이 다르면 실패해야 합니다.")
            } catch {
                XCTAssertTrue(error is TransferFailure)
            }
            XCTAssertEqual(transport.recordedMethods, ["POST", "PUT", "PATCH"])
            XCTAssertTrue(stagedExists(item))
        }
    #endif

    func testUnusedCopiesAreRemoved() throws {
        for name in ["used", "used.resume", "done", "done.resume", "orphan"] {
            try Data().write(to: directory.appendingPathComponent(name))
        }
        var batch = VaultUploadPlanner.batch(
            files: ["used", "done"].map { StagedUploadFile(name: $0, reference: $0, byteCount: 0) },
            folderPath: "/",
            folderID: "parent",
            existingNames: []
        )
        batch.items[1].state = .done
        VaultUploadPlanner.removeUnusedCopies(in: directory, batches: [batch])
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(),
            ["used", "used.resume"]
        )
    }
}

/// 받은 만큼 기억하고 이어 받는 가짜 Drive입니다. 세션은 하나만 살아 있습니다.
private final class ResumableTransport: DriveHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var received = Data()
    private var sentByteCount = 0
    private var sessionCount = 0
    private var isExpired = false

    var data: Data {
        lock.withLock { received }
    }

    var sentBytes: Int {
        lock.withLock { sentByteCount }
    }

    var sessions: Int {
        lock.withLock { sessionCount }
    }

    func expireSession() {
        lock.withLock { isExpired = true }
    }

    func send(_ request: DriveHTTPRequest) async throws -> DriveHTTPResponse {
        lock.withLock { respond(to: request) }
    }

    private func respond(to request: DriveHTTPRequest) -> DriveHTTPResponse {
        switch request.method {
        case "POST":
            sessionCount += 1
            received = Data()
            isExpired = false
            return DriveHTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/session"])
        case "PUT":
            guard !isExpired else {
                return DriveHTTPResponse(statusCode: 404)
            }
            // "bytes 0-9/100" 또는 상태를 묻는 "bytes */100"입니다.
            let range = (request.header(forField: "Content-Range") ?? "").dropFirst("bytes ".count).split(separator: "/")
            if let start = range[0].split(separator: "-").first.flatMap({ Int($0) }), let body = request.body {
                received = received.prefix(start) + body
                sentByteCount += body.count
            }
            guard received.count == Int(range[1]) else {
                let headers = received.isEmpty ? [:] : ["Range": "bytes=0-\(received.count - 1)"]
                return DriveHTTPResponse(statusCode: 308, headers: headers)
            }
            let json = #"{"id":"new-file","name":"enc","mimeType":"application/octet-stream"}"#
            return DriveHTTPResponse(statusCode: 200, body: Data(json.utf8))
        default:
            return DriveHTTPResponse(statusCode: 200, body: Data(#"{"files":[]}"#.utf8))
        }
    }
}

/// 멈췄다가 다시 시작한 업로드가 이어지는지, 이으면 안 될 때 새 nonce를 쓰는지 확인합니다.
final class UploadResumeTests: XCTestCase {
    private var directory = URL(fileURLWithPath: "/")
    private let plain = makePlaintext(byteCount: 400_000)
    private let transport = ResumableTransport()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try plain.write(to: directory.appendingPathComponent("copy"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func uploadTask(progress: @escaping @Sendable (Int64) async -> Void) -> Task<Void, Error> {
        let executor = VaultTransferExecutor(
            client: DriveClient(tokenProvider: UploadTokenProvider(), transport: transport),
            crypt: sharedTransferCrypt,
            uploadStagingDirectory: directory
        )
        let item = TransferItem(
            batchID: "b",
            direction: .upload,
            name: "영상.mp4",
            sourceReference: "copy",
            destinationParentID: "parent",
            totalBytes: Int64(plain.count)
        )
        return Task {
            try await executor.transfer(item: item, pace: TransferPace(chunkByteCount: 256 * 1_024), progress: progress)
        }
    }

    private func upload(progress: @escaping @Sendable (Int64) async -> Void = { _ in }) async throws {
        try await uploadTask(progress: progress).value
    }

    /// 첫 조각을 보낸 뒤 멈춥니다.
    private func uploadAndPause() async {
        let task = uploadTask { bytes in
            if bytes > 200_000 {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(transport.data.count, 256 * 1_024)
    }

    private var fileNames: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()) ?? []
    }

    func testPausedUploadSendsOnlyTheRest() async throws {
        await uploadAndPause()
        XCTAssertEqual(fileNames, ["copy", "copy.resume"])
        let first = FirstProgress()
        try await upload { await first.record($0) }
        XCTAssertEqual(transport.sessions, 1)
        XCTAssertEqual(transport.sentBytes, VaultCrypt.cipherSize(plainSize: plain.count))
        XCTAssertEqual(try sharedTransferCrypt.decrypt(transport.data), plain)
        let start = await first.value
        XCTAssertEqual(start, 3 * 65_536, "진행률이 0으로 돌아가지 않습니다")
        XCTAssertEqual(fileNames, [])
    }

    func testChangedSourceStartsOverWithNewNonce() async throws {
        await uploadAndPause()
        let oldHeader = transport.data.prefix(32)
        let copy = directory.appendingPathComponent("copy")
        let changed = Data(plain.reversed())
        try changed.write(to: copy)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: copy.path)
        try await upload()
        XCTAssertEqual(transport.sessions, 2)
        XCTAssertNotEqual(transport.data.prefix(32), oldHeader)
        XCTAssertEqual(try sharedTransferCrypt.decrypt(transport.data), changed)
    }

    func testExpiredSessionStartsOverWithNewNonce() async throws {
        await uploadAndPause()
        let oldHeader = transport.data.prefix(32)
        transport.expireSession()
        try await upload()
        XCTAssertEqual(transport.sessions, 2)
        XCTAssertNotEqual(transport.data.prefix(32), oldHeader)
        XCTAssertEqual(try sharedTransferCrypt.decrypt(transport.data), plain)
    }

    func testCompletedSessionIsNotSentAgain() async throws {
        let copy = directory.appendingPathComponent("copy")
        let kept = directory.appendingPathComponent("kept")
        // 수정 시각은 다시 쓸 때 소수점 아래가 잘리므로 정수 초로 맞춥니다.
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: copy.path)
        await uploadAndPause()
        // 다 올렸지만 정리하기 전에 앱이 꺼진 상황입니다.
        try FileManager.default.copyItem(at: directory.appendingPathComponent("copy.resume"), to: kept)
        try await upload()
        try plain.write(to: copy)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: copy.path)
        try FileManager.default.moveItem(at: kept, to: directory.appendingPathComponent("copy.resume"))
        let sent = transport.sentBytes
        try await upload()
        XCTAssertEqual(transport.sentBytes, sent)
        XCTAssertEqual(transport.sessions, 1)
        XCTAssertEqual(fileNames, [])
    }
}

private actor FirstProgress {
    private(set) var value: Int64?

    func record(_ bytes: Int64) {
        value = value ?? bytes
    }
}
