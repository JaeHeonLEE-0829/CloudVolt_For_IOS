import DriveClient
import Foundation
import VaultCore
import VaultCrypto
import XCTest

/// 디버그 빌드 scrypt가 느려 키 파생은 한 번만 수행해 공유합니다.
let sharedTransferCrypt = VaultCrypt(password: "pipeline-password", password2: "pipeline-salt")

actor ProgressRecorder {
    private(set) var last: Int64 = -1

    func record(_ bytes: Int64) {
        last = bytes
    }
}

func makePlaintext(byteCount: Int) -> Data {
    Data((0 ..< byteCount).map { UInt8(($0 * 31 + 7) % 251) })
}

final class EncryptedTransferPipelineTests: XCTestCase {
    private func uploadToMemory(_ plaintext: Data) async throws -> MemoryChunkSink {
        let sink = MemoryChunkSink()
        try await EncryptedTransferPipeline.upload(
            source: MemoryChunkSource(data: plaintext),
            sink: sink,
            crypt: sharedTransferCrypt
        ) { _ in }
        return sink
    }

    func testMemoryRoundTripAcrossChunkBoundaries() async throws {
        for byteCount in [0, 1, 65_535, 65_536, 65_537, 200_000] {
            let plaintext = makePlaintext(byteCount: byteCount)
            let cipherSink = try await uploadToMemory(plaintext)
            let cipher = await cipherSink.data
            XCTAssertEqual(cipher.count, VaultCrypt.cipherSize(plainSize: byteCount), "크기 \(byteCount)")

            let plainSink = MemoryChunkSink()
            let progress = ProgressRecorder()
            try await EncryptedTransferPipeline.download(
                source: MemoryChunkSource(data: cipher),
                sink: plainSink,
                crypt: sharedTransferCrypt,
                cipherSize: Int64(cipher.count)
            ) { bytes in
                await progress.record(bytes)
            }
            let restored = await plainSink.data
            XCTAssertEqual(restored, plaintext, "크기 \(byteCount)")
            let lastProgress = await progress.last
            XCTAssertEqual(lastProgress, Int64(byteCount), "크기 \(byteCount)")
        }
    }

    func testUploadWritesIn256KiBUnits() async throws {
        let plaintext = makePlaintext(byteCount: 1_024 * 1_024)
        let sink = try await uploadToMemory(plaintext)
        let writeSizes = await sink.writeSizes
        XCTAssertGreaterThan(writeSizes.count, 1)
        for size in writeSizes.dropLast() {
            XCTAssertEqual(size, 256 * 1_024)
        }
        XCTAssertEqual(
            writeSizes.reduce(0, +),
            VaultCrypt.cipherSize(plainSize: plaintext.count)
        )
    }

    func testDownloadResumeFromArbitraryOffset() async throws {
        let plaintext = makePlaintext(byteCount: 200_000)
        let cipherSink = try await uploadToMemory(plaintext)
        let cipher = await cipherSink.data

        let resumeOffset: Int64 = 70_000
        let plainSink = MemoryChunkSink()
        try await EncryptedTransferPipeline.download(
            source: MemoryChunkSource(data: cipher),
            sink: plainSink,
            crypt: sharedTransferCrypt,
            cipherSize: Int64(cipher.count),
            resumePlainOffset: resumeOffset
        ) { _ in }
        let restored = await plainSink.data
        XCTAssertEqual(restored.count, plaintext.count)
        XCTAssertEqual(
            restored.subdata(in: Int(resumeOffset) ..< restored.count),
            plaintext.subdata(in: Int(resumeOffset) ..< plaintext.count)
        )
    }

    func testUploadResumeWithExistingHeader() async throws {
        let plaintext = makePlaintext(byteCount: 200_000)
        let fullSink = try await uploadToMemory(plaintext)
        let fullCipher = await fullSink.data
        let header = fullCipher.subdata(in: 0 ..< VaultCryptoModule.headerByteCount)
        let resumePlain: Int64 = 65_536
        let cipherPrefixCount = VaultCryptoModule.headerByteCount + VaultCryptoModule.cipherChunkByteCount

        let resumedSink = MemoryChunkSink()
        try await resumedSink.write(
            offset: 0,
            data: fullCipher.subdata(in: 0 ..< cipherPrefixCount)
        )
        try await EncryptedTransferPipeline.upload(
            source: MemoryChunkSource(data: plaintext),
            sink: resumedSink,
            crypt: sharedTransferCrypt,
            existingHeader: header,
            resumePlainOffset: resumePlain
        ) { _ in }
        let resumedCipher = await resumedSink.data
        XCTAssertEqual(resumedCipher, fullCipher)
    }

    func testUploadResumeRejectsUnalignedOffsetAndMissingHeader() async {
        let plaintext = makePlaintext(byteCount: 200_000)
        do {
            try await EncryptedTransferPipeline.upload(
                source: MemoryChunkSource(data: plaintext),
                sink: MemoryChunkSink(),
                crypt: sharedTransferCrypt,
                existingHeader: Data(count: VaultCryptoModule.headerByteCount),
                resumePlainOffset: 70_000
            ) { _ in }
            XCTFail("정렬되지 않은 재개 지점은 실패해야 합니다.")
        } catch let error as TransferPipelineError {
            XCTAssertEqual(error, .resumeOffsetNotAligned)
        } catch {
            XCTFail("예상하지 못한 오류: \(error)")
        }
        do {
            try await EncryptedTransferPipeline.upload(
                source: MemoryChunkSource(data: plaintext),
                sink: MemoryChunkSink(),
                crypt: sharedTransferCrypt,
                resumePlainOffset: 65_536
            ) { _ in }
            XCTFail("헤더 없는 재개는 실패해야 합니다.")
        } catch let error as TransferPipelineError {
            XCTAssertEqual(error, .invalidOffset)
        } catch {
            XCTFail("예상하지 못한 오류: \(error)")
        }
    }

    func testLocalFileChunkRoundTripWithResumeSink() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("transfer-files-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sourceURL = directory.appendingPathComponent("원본.bin")
        let destinationURL = directory.appendingPathComponent("하위/복사본.bin")
        let plaintext = makePlaintext(byteCount: 150_000)
        try plaintext.write(to: sourceURL)

        let source = try LocalFileChunkSource(fileURL: sourceURL)
        XCTAssertEqual(source.totalBytes, Int64(plaintext.count))
        let firstChunk = try await source.read(offset: 0, length: 10)
        XCTAssertEqual(firstChunk, plaintext.subdata(in: 0 ..< 10))

        let sink = try LocalFileChunkSink(fileURL: destinationURL)
        try await sink.write(offset: 0, data: plaintext.subdata(in: 0 ..< 100_000))
        try await sink.finish()
        let resumeSink = try LocalFileChunkSink(fileURL: destinationURL, resume: true)
        try await resumeSink.write(
            offset: 100_000,
            data: plaintext.subdata(in: 100_000 ..< plaintext.count)
        )
        try await resumeSink.finish()
        XCTAssertEqual(try Data(contentsOf: destinationURL), plaintext)
    }
}

// MARK: - VaultTransferExecutor 통합 (Mock Drive)

private struct StubTokenProvider: DriveAccessTokenProviding {
    func accessToken() async throws -> String {
        "dummy-token"
    }
}

/// 업로드 바이트를 모아 두고 Range 다운로드를 흉내 내는 Mock 전송입니다.
private final class MockDriveTransport: DriveHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var uploaded = Data()
    private var putCount = 0
    private var postCount = 0
    private var ranges: [String] = []
    var downloadData = Data()
    /// 첫 PUT에서 절반만 받았다고 응답할지 여부입니다.
    var shortFirstPut = false
    /// 첫 PUT에서 연결이 끊길지 여부입니다.
    var breaksFirstPut = false

    var uploadedData: Data {
        lock.withLock { uploaded }
    }

    var recordedPutCount: Int {
        lock.withLock { putCount }
    }

    var recordedPostCount: Int {
        lock.withLock { postCount }
    }

    var recordedRanges: [String] {
        lock.withLock { ranges }
    }

    func send(_ request: DriveHTTPRequest) async throws -> DriveHTTPResponse {
        switch request.method {
        case "POST":
            lock.withLock { postCount += 1 }
            return DriveHTTPResponse(
                statusCode: 200,
                headers: ["Location": "https://upload.example/session"]
            )
        case "PUT":
            if breaksFirstPut, recordedPutCount < 2 {
                return try breakFirstPut()
            }
            return handlePut(request)
        case "GET":
            return handleGet(request)
        default:
            throw DriveError.invalidRequest
        }
    }

    /// 첫 요청은 끊고, 이어지는 상태 조회에는 받은 것이 없다고 답합니다.
    private func breakFirstPut() throws -> DriveHTTPResponse {
        let count = lock.withLock {
            putCount += 1
            return putCount
        }
        if count == 1 {
            throw DriveError.connectionInterrupted
        }
        return DriveHTTPResponse(statusCode: 308)
    }

    private func handlePut(_ request: DriveHTTPRequest) -> DriveHTTPResponse {
        let body = request.body ?? Data()
        let range = request.header(forField: "Content-Range") ?? ""
        // 형식: bytes 시작-끝/전체
        let bounds = range.dropFirst("bytes ".count).split(separator: "/").first ?? ""
        let start = Int(bounds.split(separator: "-").first ?? "0") ?? 0
        let total = Int(range.split(separator: "/").last ?? "0") ?? 0
        return lock.withLock {
            putCount += 1
            if uploaded.count < start + body.count {
                uploaded.append(Data(count: start + body.count - uploaded.count))
            }
            uploaded.replaceSubrange(start ..< start + body.count, with: body)
            if shortFirstPut, putCount == 1 {
                let received = start + body.count / 2
                return DriveHTTPResponse(
                    statusCode: 308,
                    headers: ["Range": "bytes=0-\(received - 1)"]
                )
            }
            let json = #"{"id":"uploaded-file","name":"enc","mimeType":"application/octet-stream","size":"\#(total)"}"#
            return DriveHTTPResponse(statusCode: 200, body: Data(json.utf8))
        }
    }

    private func handleGet(_ request: DriveHTTPRequest) -> DriveHTTPResponse {
        let range = request.header(forField: "Range") ?? ""
        lock.withLock { ranges.append(range) }
        let bounds = range.dropFirst("bytes=".count).split(separator: "-")
        let start = bounds.first.flatMap { Int($0) } ?? 0
        let end = bounds.last.flatMap { Int($0) } ?? (downloadData.count - 1)
        let slice = downloadData.subdata(in: start ..< min(downloadData.count, end + 1))
        return DriveHTTPResponse(statusCode: 206, body: slice)
    }
}

final class VaultTransferExecutorTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("transfer-executor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func testUploadFileHandlesShort308Response() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plaintext = makePlaintext(byteCount: 100_000)
        let sourceURL = directory.appendingPathComponent("문서.bin")
        try plaintext.write(to: sourceURL)

        let transport = MockDriveTransport()
        transport.shortFirstPut = true
        let client = DriveClient(tokenProvider: StubTokenProvider(), transport: transport)
        let executor = VaultTransferExecutor(client: client, crypt: sharedTransferCrypt)
        let item = TransferItem(
            batchID: "b",
            direction: .upload,
            name: "문서.bin",
            sourceReference: sourceURL.path,
            destinationParentID: "parent-folder",
            totalBytes: Int64(plaintext.count)
        )
        let progress = ProgressRecorder()
        try await executor.transfer(item: item) { bytes in
            await progress.record(bytes)
        }
        let lastProgress = await progress.last
        XCTAssertEqual(lastProgress, Int64(plaintext.count))
        XCTAssertEqual(transport.recordedPutCount, 2)
        let decrypted = try sharedTransferCrypt.decrypt(transport.uploadedData)
        XCTAssertEqual(decrypted, plaintext)
    }

    func testDownloadFileResumesFromTransferredBytes() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plaintext = makePlaintext(byteCount: 200_000)
        let cipher = try sharedTransferCrypt.encrypt(plaintext)
        let destinationURL = directory.appendingPathComponent("받은 파일.bin")
        let resumeOffset = 70_000
        try plaintext.subdata(in: 0 ..< resumeOffset).write(to: destinationURL)

        let transport = MockDriveTransport()
        transport.downloadData = cipher
        let client = DriveClient(tokenProvider: StubTokenProvider(), transport: transport)
        let executor = VaultTransferExecutor(client: client, crypt: sharedTransferCrypt)
        let item = TransferItem(
            batchID: "b",
            direction: .download,
            name: "받은 파일.bin",
            sourceReference: "drive-file",
            destinationReference: destinationURL.path,
            totalBytes: Int64(plaintext.count),
            cipherBytes: Int64(cipher.count),
            transferredBytes: Int64(resumeOffset)
        )
        try await executor.transfer(item: item) { _ in }
        XCTAssertEqual(try Data(contentsOf: destinationURL), plaintext)
        // 헤더를 읽은 뒤 두 번째 암호 청크(오프셋 65584)부터 끝까지 요청 하나로 이어받아야 합니다.
        XCTAssertEqual(transport.recordedRanges, ["bytes=0-31", "bytes=65584-\(cipher.count - 1)"])
    }

    func testPaceSetsRequestSizeAndRateLimit() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plaintext = makePlaintext(byteCount: 200_000)
        let cipher = try sharedTransferCrypt.encrypt(plaintext)
        let destinationURL = directory.appendingPathComponent("받은 파일.bin")
        let transport = MockDriveTransport()
        transport.downloadData = cipher
        let client = DriveClient(tokenProvider: StubTokenProvider(), transport: transport)
        let executor = VaultTransferExecutor(client: client, crypt: sharedTransferCrypt)
        let item = TransferItem(
            batchID: "b",
            direction: .download,
            name: "받은 파일.bin",
            sourceReference: "drive-file",
            destinationReference: destinationURL.path,
            totalBytes: Int64(plaintext.count),
            cipherBytes: Int64(cipher.count)
        )
        let waits = SleepRecorder()
        let gate = TransferRateLimitGate(bytesPerSecond: 100_000) { await waits.record($0) }
        let pace = TransferPace(rateGate: gate, chunkByteCount: 2 * VaultCryptoModule.cipherChunkByteCount)
        try await executor.transfer(item: item, pace: pace) { _ in }
        XCTAssertEqual(try Data(contentsOf: destinationURL), plaintext)
        XCTAssertEqual(
            transport.recordedRanges,
            ["bytes=0-31", "bytes=32-131135", "bytes=131136-\(cipher.count - 1)"]
        )
        let delays = await waits.delays
        XCTAssertFalse(delays.isEmpty)
    }

    func testUploadContinuesAfterConnectionBreaks() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plaintext = makePlaintext(byteCount: 100_000)
        let sourceURL = directory.appendingPathComponent("문서.bin")
        try plaintext.write(to: sourceURL)
        let transport = MockDriveTransport()
        transport.breaksFirstPut = true
        let client = DriveClient(tokenProvider: StubTokenProvider(), transport: transport)
        let item = TransferItem(
            batchID: "b",
            direction: .upload,
            name: "문서.bin",
            sourceReference: sourceURL.path,
            destinationParentID: "parent-folder",
            totalBytes: Int64(plaintext.count)
        )
        try await VaultTransferExecutor(client: client, crypt: sharedTransferCrypt).transfer(item: item) { _ in }
        // 끊긴 조각, 받은 지점 조회, 다시 보낸 조각입니다. 새 세션은 열지 않습니다.
        XCTAssertEqual(transport.recordedPutCount, 3)
        XCTAssertEqual(transport.recordedPostCount, 1)
        XCTAssertEqual(try sharedTransferCrypt.decrypt(transport.uploadedData), plaintext)
    }

    func testDownloadFolderCreatesLocalDirectory() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folderURL = directory.appendingPathComponent("새 폴더", isDirectory: true)
        let transport = MockDriveTransport()
        let client = DriveClient(tokenProvider: StubTokenProvider(), transport: transport)
        let executor = VaultTransferExecutor(client: client, crypt: sharedTransferCrypt)
        let item = TransferItem(
            batchID: "b",
            direction: .download,
            name: "새 폴더",
            isDirectory: true,
            destinationReference: folderURL.path
        )
        try await executor.transfer(item: item) { _ in }
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }
}
