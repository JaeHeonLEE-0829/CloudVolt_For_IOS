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
        for name in ["used", "done", "orphan"] {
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
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["used"])
    }
}
