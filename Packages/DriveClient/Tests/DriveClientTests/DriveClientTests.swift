import DriveClient
import Foundation
import XCTest
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private struct StubTokenProvider: DriveAccessTokenProviding {
    var token = "dummy-token"
    func accessToken() async throws -> String {
        token
    }
}

/// 요청을 기록하고 준비된 응답을 순서대로 돌려주는 Mock 전송입니다.
private final class MockTransport: DriveHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedRequests: [DriveHTTPRequest] = []
    private var queuedResponses: [Result<DriveHTTPResponse, Error>]
    private let handler: (@Sendable (DriveHTTPRequest) throws -> DriveHTTPResponse)?

    init(responses: [DriveHTTPResponse]) {
        queuedResponses = responses.map { .success($0) }
        handler = nil
    }

    init(handler: @escaping @Sendable (DriveHTTPRequest) throws -> DriveHTTPResponse) {
        queuedResponses = []
        self.handler = handler
    }

    var requests: [DriveHTTPRequest] {
        lock.withLock { recordedRequests }
    }

    func send(_ request: DriveHTTPRequest) async throws -> DriveHTTPResponse {
        let next = lock.withLock { () -> Result<DriveHTTPResponse, Error>? in
            recordedRequests.append(request)
            return queuedResponses.isEmpty ? nil : queuedResponses.removeFirst()
        }
        if let handler {
            return try handler(request)
        }
        guard let next else {
            throw DriveError.invalidResponse
        }
        return try next.get()
    }
}

/// 재시도 대기 시간을 기록하는 테스트 도우미입니다.
private final class DelayRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []

    var delays: [TimeInterval] {
        lock.withLock { recorded }
    }

    func record(_ seconds: TimeInterval) {
        lock.withLock { recorded.append(seconds) }
    }
}

private func jsonResponse(_ statusCode: Int = 200, _ json: String, headers: [String: String] = [:]) -> DriveHTTPResponse {
    DriveHTTPResponse(statusCode: statusCode, headers: headers, body: Data(json.utf8))
}

private func makeClient(_ transport: MockTransport) -> DriveClient {
    // 재시도 대기는 테스트에서 실제로 기다리지 않습니다.
    DriveClient(tokenProvider: StubTokenProvider(), transport: transport, sleep: { _ in })
}

private func queryItems(of request: DriveHTTPRequest) -> [String: String] {
    let components = URLComponents(url: request.url, resolvingAgainstBaseURL: false)
    var result: [String: String] = [:]
    for item in components?.queryItems ?? [] {
        result[item.name] = item.value
    }
    return result
}

private func jsonBody(of request: DriveHTTPRequest) -> [String: Any] {
    guard let body = request.body,
          let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    else {
        return [:]
    }
    return object
}

final class DriveClientTests: XCTestCase {
    func testDefaultConfigurationUsesVaultFolder() {
        let configuration = DriveClientConfiguration()
        XCTAssertEqual(configuration.vaultFolderName, "vault")
        XCTAssertEqual(configuration.baseURL.absoluteString, "https://www.googleapis.com/drive/v3/")
        XCTAssertEqual(configuration.uploadBaseURL.absoluteString, "https://www.googleapis.com/upload/drive/v3/")
    }

    func testListFilesRequestDoesNotEmbedCredentials() {
        let request = DriveRequestBuilder().makeListFilesRequest()
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertTrue(request.url?.absoluteString.contains("/drive/v3/files") == true)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testQueryEscaping() {
        XCTAssertEqual(DriveListOptions.escapeQueryValue("a'b\\c"), "a\\'b\\\\c")
        let options = DriveListOptions(parentID: "folder'1", nameContains: "x\\y", trashed: false)
        XCTAssertEqual(options.query, "'folder\\'1' in parents and name contains 'x\\\\y' and trashed = false")
        XCTAssertNil(DriveListOptions().query)
    }

    func testListFilesRequestAndParsing() async throws {
        let transport = MockTransport(responses: [
            jsonResponse(200, """
            {"nextPageToken":"page-2","incompleteSearch":false,"files":[
              {"id":"file-1","name":"encrypted-name","mimeType":"application/octet-stream",
               "size":"12345","createdTime":"2026-12-01T10:00:00.123Z",
               "modifiedTime":"2026-12-02T10:00:00Z","parents":["folder-1"],"trashed":false,
               "md5Checksum":"abc","version":"7"},
              {"id":"folder-2","name":"sub","mimeType":"application/vnd.google-apps.folder","trashed":true}
            ]}
            """),
        ])
        let options = DriveListOptions(
            parentID: "folder-1",
            trashed: false,
            pageSize: 100,
            pageToken: "page-1",
            orderBy: "modifiedTime desc"
        )
        let response = try await makeClient(transport).listFiles(options: options)

        XCTAssertEqual(response.nextPageToken, "page-2")
        XCTAssertEqual(response.files.count, 2)
        XCTAssertEqual(response.files[0].size, 12_345)
        XCTAssertNotNil(response.files[0].createdTime)
        XCTAssertNotNil(response.files[0].modifiedTime)
        XCTAssertFalse(response.files[0].isFolder)
        XCTAssertTrue(response.files[1].isFolder)
        XCTAssertTrue(response.files[1].trashed)
        XCTAssertNil(response.files[1].size)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.header(forField: "Authorization"), "Bearer dummy-token")
        let query = queryItems(of: request)
        XCTAssertEqual(query["q"], "'folder-1' in parents and trashed = false")
        XCTAssertEqual(query["pageSize"], "100")
        XCTAssertEqual(query["pageToken"], "page-1")
        XCTAssertEqual(query["orderBy"], "modifiedTime desc")
        XCTAssertTrue(query["fields"]?.contains("files(id,name") == true)
    }

    func testListAllFilesFollowsPagination() async throws {
        let transport = MockTransport(responses: [
            jsonResponse(200, #"{"nextPageToken":"p2","files":[{"id":"a","name":"a","mimeType":"text/plain"}]}"#),
            jsonResponse(200, #"{"files":[{"id":"b","name":"b","mimeType":"text/plain"}]}"#),
        ])
        let files = try await makeClient(transport).listAllFiles()
        XCTAssertEqual(files.map(\.id), ["a", "b"])
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(queryItems(of: transport.requests[1])["pageToken"], "p2")
    }

    func testFileMetadata() async throws {
        let transport = MockTransport(responses: [
            jsonResponse(200, #"{"id":"file/1","name":"n","mimeType":"text/plain","size":"3"}"#),
        ])
        let file = try await makeClient(transport).fileMetadata(id: "file/1")
        XCTAssertEqual(file.size, 3)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertTrue(request.url.absoluteString.contains("/files/file%2F1"))
    }

    func testRangeDownload() async throws {
        let transport = MockTransport(responses: [
            DriveHTTPResponse(
                statusCode: 206,
                headers: ["Content-Range": "bytes 10-19/100"],
                body: Data("0123456789".utf8)
            ),
            DriveHTTPResponse(statusCode: 200, body: Data("full".utf8)),
        ])
        let client = makeClient(transport)
        let chunk = try await client.downloadChunk(fileID: "file-1", range: 10 ... 19)
        XCTAssertEqual(chunk.data, Data("0123456789".utf8))
        XCTAssertEqual(chunk.totalSize, 100)
        XCTAssertEqual(transport.requests[0].header(forField: "Range"), "bytes=10-19")
        XCTAssertEqual(queryItems(of: transport.requests[0])["alt"], "media")

        let full = try await client.download(fileID: "file-1")
        XCTAssertEqual(full, Data("full".utf8))
        XCTAssertNil(transport.requests[1].header(forField: "Range"))
    }

    func testCreateFolderMoveRenameTrashRestoreDelete() async throws {
        let fileJSON = #"{"id":"f1","name":"n","mimeType":"text/plain"}"#
        let transport = MockTransport(responses: [
            jsonResponse(200, #"{"id":"dir1","name":"새 폴더","mimeType":"application/vnd.google-apps.folder"}"#),
            jsonResponse(200, fileJSON),
            jsonResponse(200, fileJSON),
            jsonResponse(200, fileJSON),
            jsonResponse(200, fileJSON),
            DriveHTTPResponse(statusCode: 204),
        ])
        let client = makeClient(transport)

        let folder = try await client.createFolder(name: "새 폴더", parentID: "root-1")
        XCTAssertTrue(folder.isFolder)
        XCTAssertEqual(transport.requests[0].method, "POST")
        XCTAssertEqual(jsonBody(of: transport.requests[0])["mimeType"] as? String, DriveFile.folderMimeType)
        XCTAssertEqual(jsonBody(of: transport.requests[0])["parents"] as? [String], ["root-1"])

        _ = try await client.move(fileID: "f1", addParents: ["dir1"], removeParents: ["root-1"])
        XCTAssertEqual(transport.requests[1].method, "PATCH")
        XCTAssertEqual(queryItems(of: transport.requests[1])["addParents"], "dir1")
        XCTAssertEqual(queryItems(of: transport.requests[1])["removeParents"], "root-1")

        _ = try await client.rename(fileID: "f1", name: "새 이름")
        XCTAssertEqual(jsonBody(of: transport.requests[2])["name"] as? String, "새 이름")

        _ = try await client.trash(fileID: "f1")
        XCTAssertEqual(jsonBody(of: transport.requests[3])["trashed"] as? Bool, true)

        _ = try await client.restoreFromTrash(fileID: "f1")
        XCTAssertEqual(jsonBody(of: transport.requests[4])["trashed"] as? Bool, false)

        try await client.deletePermanently(fileID: "f1")
        XCTAssertEqual(transport.requests[5].method, "DELETE")
    }

    func testCopyFileRequest() async throws {
        let transport = MockTransport(responses: [
            jsonResponse(200, #"{"id":"f2","name":"복사본","mimeType":"text/plain","parents":["dir1"]}"#),
        ])
        let client = makeClient(transport)

        let copied = try await client.copyFile(fileID: "f1", name: "복사본", parentID: "dir1")
        XCTAssertEqual(copied.id, "f2")
        XCTAssertEqual(transport.requests[0].method, "POST")
        XCTAssertTrue(transport.requests[0].url.path.hasSuffix("/files/f1/copy"))
        XCTAssertEqual(jsonBody(of: transport.requests[0])["name"] as? String, "복사본")
        XCTAssertEqual(jsonBody(of: transport.requests[0])["parents"] as? [String], ["dir1"])
    }

    func testChangesAndAbout() async throws {
        let transport = MockTransport(responses: [
            jsonResponse(200, #"{"startPageToken":"token-1"}"#),
            jsonResponse(200, """
            {"newStartPageToken":"token-2","changes":[
              {"changeType":"file","fileId":"f1","removed":false,"time":"2026-12-01T00:00:00Z",
               "file":{"id":"f1","name":"n","mimeType":"text/plain","size":"10"}},
              {"changeType":"file","fileId":"f2","removed":true}
            ]}
            """),
            jsonResponse(200, """
            {"storageQuota":{"limit":"1000","usage":"250","usageInDrive":"200","usageInDriveTrash":"50"},
             "user":{"displayName":"사용자","emailAddress":"user@example.com"},
             "maxUploadSize":"5497558138880"}
            """),
        ])
        let client = makeClient(transport)

        let token = try await client.changesStartPageToken()
        XCTAssertEqual(token, "token-1")
        XCTAssertTrue(transport.requests[0].url.path.hasSuffix("/changes/startPageToken"))

        let changes = try await client.listChanges(pageToken: token)
        XCTAssertEqual(changes.newStartPageToken, "token-2")
        XCTAssertEqual(changes.changes.count, 2)
        XCTAssertEqual(changes.changes[0].file?.size, 10)
        XCTAssertTrue(changes.changes[1].removed)
        XCTAssertEqual(queryItems(of: transport.requests[1])["pageToken"], "token-1")

        let about = try await client.about()
        XCTAssertEqual(about.storageQuota?.limit, 1_000)
        XCTAssertEqual(about.storageQuota?.remainingBytes, 750)
        XCTAssertEqual(about.storageQuota?.usedFraction ?? 0, 0.25, accuracy: 0.000_1)
        XCTAssertEqual(about.maxUploadSize, 5_497_558_138_880)
    }

    func testVaultIsEmptyUsesRawChildrenWithoutDecryption() async throws {
        // 이름이 암호화돼 복호화할 수 없는 자식이 있어도 비어 있지 않다고 판정해야 합니다.
        let transport = MockTransport(responses: [
            jsonResponse(200, #"{"files":[{"id":"raw-1","name":"!!!복호화불가!!!","mimeType":"application/octet-stream"}]}"#),
            jsonResponse(200, #"{"files":[]}"#),
        ])
        let client = makeClient(transport)
        let notEmpty = try await client.vaultIsEmpty(rawVaultFolderID: "vault-folder")
        XCTAssertFalse(notEmpty)
        XCTAssertEqual(queryItems(of: transport.requests[0])["q"], "'vault-folder' in parents")
        XCTAssertEqual(queryItems(of: transport.requests[0])["pageSize"], "1")

        let empty = try await client.vaultIsEmpty(rawVaultFolderID: "vault-folder")
        XCTAssertTrue(empty)
    }
}

final class DriveClientErrorAndUploadTests: XCTestCase {
    func testErrorClassification() async {
        let cases: [(DriveHTTPResponse, DriveError)] = [
            (jsonResponse(401, #"{"error":{"errors":[{"reason":"authError"}]}}"#), .unauthorized),
            (jsonResponse(403, #"{"error":{"errors":[{"reason":"insufficientPermissions"}]}}"#), .forbidden),
            (
                jsonResponse(403, #"{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}"#, headers: ["Retry-After": "30"]),
                .rateLimited(retryAfterSeconds: 30)
            ),
            (
                jsonResponse(403, #"{"error":{"errors":[{"reason":"rateLimitExceeded"}]}}"#),
                .rateLimited(retryAfterSeconds: nil)
            ),
            (jsonResponse(429, "{}", headers: ["Retry-After": "5"]), .rateLimited(retryAfterSeconds: 5)),
            (jsonResponse(404, #"{"error":{"errors":[{"reason":"notFound"}]}}"#), .notFound),
            (
                jsonResponse(403, #"{"error":{"errors":[{"reason":"storageQuotaExceeded"}]}}"#),
                .storageQuotaExceeded
            ),
            (jsonResponse(503, "{}"), .serverError(statusCode: 503, retryAfterSeconds: nil)),
            (jsonResponse(400, "{}"), .unexpectedStatus(statusCode: 400)),
        ]
        for (response, expected) in cases {
            // 재시도 가능한 오류는 GET 재시도 횟수만큼 같은 응답을 준비합니다.
            let client = makeClient(MockTransport(responses: [response, response, response]))
            do {
                _ = try await client.about()
                XCTFail("오류가 발생해야 합니다: \(expected)")
            } catch let error as DriveError {
                XCTAssertEqual(error, expected)
            } catch {
                XCTFail("DriveError가 아닙니다: \(error)")
            }
        }
    }

    func testErrorRetryableAndMessageHidesSecrets() async {
        XCTAssertTrue(DriveError.rateLimited(retryAfterSeconds: 1).isRetryable)
        XCTAssertTrue(DriveError.serverError(statusCode: 500, retryAfterSeconds: nil).isRetryable)
        XCTAssertTrue(DriveError.networkUnavailable.isRetryable)
        XCTAssertFalse(DriveError.unauthorized.isRetryable)
        XCTAssertFalse(DriveError.storageQuotaExceeded.isRetryable)
        XCTAssertEqual(DriveError.rateLimited(retryAfterSeconds: 42).retryAfter, 42)

        let secretBody = #"{"error":{"message":"dummy-token file-secret-id 응답본문","errors":[{"reason":"authError"}]}}"#
        let client = makeClient(MockTransport(responses: [jsonResponse(401, secretBody)]))
        do {
            _ = try await client.fileMetadata(id: "file-secret-id")
            XCTFail("오류가 발생해야 합니다")
        } catch let error as DriveError {
            let message = error.localizedDescription
            XCTAssertFalse(message.contains("dummy-token"))
            XCTAssertFalse(message.contains("file-secret-id"))
            XCTAssertFalse(message.contains("응답본문"))
        } catch {
            XCTFail("DriveError가 아닙니다")
        }
    }

    func testNetworkAndDecodingErrors() async {
        struct Boom: Error {}
        let networkClient = makeClient(MockTransport { _ in throw Boom() })
        do {
            _ = try await networkClient.about()
            XCTFail("오류가 발생해야 합니다")
        } catch let error as DriveError {
            // URLError가 아닌 전송 오류는 오프라인으로 보지 않습니다(이슈 #28).
            XCTAssertEqual(error, .transportFailed(code: 0))
        } catch {
            XCTFail("DriveError가 아닙니다")
        }

        let decodingClient = makeClient(MockTransport(responses: [jsonResponse(200, "not-json")]))
        do {
            _ = try await decodingClient.about()
            XCTFail("오류가 발생해야 합니다")
        } catch let error as DriveError {
            XCTAssertEqual(error, .decodingFailed)
        } catch {
            XCTFail("DriveError가 아닙니다")
        }
    }

    func testResumableUploadSessionChunkAndStatus() async throws {
        let transport = MockTransport(responses: [
            DriveHTTPResponse(
                statusCode: 200,
                headers: ["Location": "https://www.googleapis.com/upload/session-1"],
                body: Data()
            ),
            DriveHTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-1023"]),
            DriveHTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-1023"]),
            jsonResponse(200, #"{"id":"up1","name":"data.bin","mimeType":"application/octet-stream","size":"2048"}"#),
        ])
        let client = makeClient(transport)
        let session = try await client.beginResumableUpload(
            name: "data.bin",
            parentID: "folder-1",
            totalSize: 2_048
        )
        XCTAssertEqual(session.uploadURL.absoluteString, "https://www.googleapis.com/upload/session-1")
        let begin = transport.requests[0]
        XCTAssertEqual(begin.method, "POST")
        XCTAssertTrue(begin.url.absoluteString.contains("/upload/drive/v3/files"))
        XCTAssertEqual(queryItems(of: begin)["uploadType"], "resumable")
        XCTAssertEqual(begin.header(forField: "X-Upload-Content-Length"), "2048")
        XCTAssertEqual(jsonBody(of: begin)["parents"] as? [String], ["folder-1"])

        let first = try await client.uploadChunk(session: session, data: Data(count: 1_024), offset: 0)
        XCTAssertEqual(first, .incomplete(receivedBytes: 1_024))
        XCTAssertEqual(transport.requests[1].method, "PUT")
        XCTAssertEqual(transport.requests[1].header(forField: "Content-Range"), "bytes 0-1023/2048")
        XCTAssertEqual(transport.requests[1].header(forField: "Content-Length"), "1024")

        let status = try await client.queryUploadStatus(session: session)
        XCTAssertEqual(status, .incomplete(receivedBytes: 1_024))
        XCTAssertEqual(transport.requests[2].header(forField: "Content-Range"), "bytes */2048")
        XCTAssertEqual(transport.requests[2].body?.count, 0)

        let second = try await client.uploadChunk(session: session, data: Data(count: 1_024), offset: 1_024)
        guard case let .completed(file) = second else {
            return XCTFail("완료되어야 합니다")
        }
        XCTAssertEqual(file.id, "up1")
        XCTAssertEqual(transport.requests[3].header(forField: "Content-Range"), "bytes 1024-2047/2048")
    }

    func testResumableUploadConvenienceResumesFromServerOffset() async throws {
        let unit = DriveClient.resumableChunkUnit
        let data = Data(count: unit + 100)
        let transport = MockTransport(responses: [
            DriveHTTPResponse(
                statusCode: 200,
                headers: ["Location": "https://www.googleapis.com/upload/session-2"]
            ),
            // 첫 청크 중 절반만 받았다고 알리면 그 지점부터 다시 보내야 합니다.
            DriveHTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-\(unit / 2 - 1)"]),
            DriveHTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-\(unit - 1)"]),
            jsonResponse(201, #"{"id":"up2","name":"big.bin","mimeType":"application/octet-stream"}"#),
        ])
        let file = try await makeClient(transport).uploadResumable(
            name: "big.bin",
            data: data,
            chunkSize: unit
        )
        XCTAssertEqual(file.id, "up2")
        XCTAssertEqual(transport.requests.count, 4)
        XCTAssertEqual(
            transport.requests[1].header(forField: "Content-Range"),
            "bytes 0-\(unit - 1)/\(data.count)"
        )
        XCTAssertEqual(
            transport.requests[2].header(forField: "Content-Range"),
            "bytes \(unit / 2)-\(data.count - 1)/\(data.count)"
        )
        XCTAssertEqual(
            transport.requests[3].header(forField: "Content-Range"),
            "bytes \(unit)-\(data.count - 1)/\(data.count)"
        )
    }

    func testResumableUploadZeroByteFile() async throws {
        let transport = MockTransport(responses: [
            DriveHTTPResponse(
                statusCode: 200,
                headers: ["Location": "https://www.googleapis.com/upload/session-3"]
            ),
            jsonResponse(200, #"{"id":"empty","name":"empty.bin","mimeType":"application/octet-stream","size":"0"}"#),
        ])
        let file = try await makeClient(transport).uploadResumable(name: "empty.bin", data: Data())
        XCTAssertEqual(file.id, "empty")
        XCTAssertEqual(transport.requests[1].header(forField: "Content-Range"), "bytes */0")
    }

    func testListTrashedFilesParsesTrashedTime() async throws {
        let transport = MockTransport(responses: [
            jsonResponse(200, """
            {"files":[
              {"id":"trash-1","name":"encrypted","mimeType":"application/octet-stream",
               "size":"42","parents":["folder-1"],"trashed":true,
               "trashedTime":"2026-12-10T10:00:00.000Z","explicitlyTrashed":true}
            ]}
            """),
        ])
        let files = try await makeClient(transport).listTrashedFiles()
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(files[0].trashed)
        XCTAssertTrue(files[0].explicitlyTrashed)
        XCTAssertNotNil(files[0].trashedTime)
        let request = try XCTUnwrap(transport.requests.first)
        let query = queryItems(of: request)
        XCTAssertEqual(query["q"], "trashed = true")
        // Drive orderBy 유효 키에 trashedTime이 없어 보내면 400이므로 없어야 합니다.
        XCTAssertNil(query["orderBy"])
        XCTAssertTrue(query["fields"]?.contains("trashedTime") == true)
        XCTAssertTrue(query["fields"]?.contains("explicitlyTrashed") == true)
    }

    func testTrashRestoreAndPermanentDeleteRequests() async throws {
        let transport = MockTransport(responses: [
            jsonResponse(200, #"{"id":"file-1","name":"encrypted","mimeType":"text/plain","trashed":true}"#),
            jsonResponse(200, #"{"id":"file-1","name":"encrypted","mimeType":"text/plain","trashed":false}"#),
            DriveHTTPResponse(statusCode: 204),
        ])
        let client = makeClient(transport)
        _ = try await client.trash(fileID: "file-1")
        _ = try await client.restoreFromTrash(fileID: "file-1")
        try await client.deletePermanently(fileID: "file-1")
        XCTAssertEqual(transport.requests.map(\.method), ["PATCH", "PATCH", "DELETE"])
        XCTAssertEqual(jsonBody(of: transport.requests[0])["trashed"] as? Bool, true)
        XCTAssertEqual(jsonBody(of: transport.requests[1])["trashed"] as? Bool, false)
    }
}

final class DriveClientRetryTests: XCTestCase {
    func testGetRetriesTransientFailuresWithBackoff() async throws {
        let transport = MockTransport(responses: [
            jsonResponse(503, "{}"),
            jsonResponse(429, "{}", headers: ["Retry-After": "2"]),
            jsonResponse(200, "{}"),
        ])
        let recorder = DelayRecorder()
        let client = DriveClient(
            tokenProvider: StubTokenProvider(),
            transport: transport,
            sleep: { seconds in recorder.record(seconds) }
        )
        _ = try await client.about()
        XCTAssertEqual(transport.requests.count, 3)
        // 첫 대기는 기본 백오프(0.5초), 두 번째는 Retry-After(2초)를 따릅니다.
        XCTAssertEqual(recorder.delays, [0.5, 2])
    }

    func testGetRetryExhaustionAndWriteDoesNotRetry() async {
        let exhausted = MockTransport(responses: [
            jsonResponse(503, "{}"),
            jsonResponse(503, "{}"),
            jsonResponse(503, "{}"),
            jsonResponse(200, "{}"),
        ])
        do {
            _ = try await makeClient(exhausted).about()
            XCTFail("오류가 발생해야 합니다")
        } catch let error as DriveError {
            XCTAssertEqual(error, .serverError(statusCode: 503, retryAfterSeconds: nil))
        } catch {
            XCTFail("DriveError가 아닙니다")
        }
        XCTAssertEqual(exhausted.requests.count, 3)

        // 쓰기(폴더 생성 POST)는 중복 생성 위험이 있어 재시도하지 않습니다.
        let writeTransport = MockTransport(responses: [
            jsonResponse(503, "{}"),
            jsonResponse(200, #"{"id":"f1","name":"x","mimeType":"application/vnd.google-apps.folder"}"#),
        ])
        do {
            _ = try await makeClient(writeTransport).createFolder(name: "x")
            XCTFail("오류가 발생해야 합니다")
        } catch let error as DriveError {
            XCTAssertEqual(error, .serverError(statusCode: 503, retryAfterSeconds: nil))
        } catch {
            XCTFail("DriveError가 아닙니다")
        }
        XCTAssertEqual(writeTransport.requests.count, 1)
    }

    func testTransportErrorDistinguishesOfflineFromInterrupted() async {
        let offline = makeClient(MockTransport { _ in throw URLError(.notConnectedToInternet) })
        do {
            _ = try await offline.about()
            XCTFail("오류가 발생해야 합니다")
        } catch let error as DriveError {
            XCTAssertEqual(error, .networkUnavailable)
        } catch {
            XCTFail("DriveError가 아닙니다")
        }

        let interrupted = makeClient(MockTransport { _ in throw URLError(.networkConnectionLost) })
        do {
            _ = try await interrupted.about()
            XCTFail("오류가 발생해야 합니다")
        } catch let error as DriveError {
            XCTAssertEqual(error, .connectionInterrupted)
            XCTAssertTrue(error.isRetryable)
            XCTAssertFalse(error.localizedDescription.contains("연결할 수 없습니다"))
        } catch {
            XCTFail("DriveError가 아닙니다")
        }

        // 온라인인데 보안 연결이 실패한 경우는 원래 코드를 남깁니다(이슈 #28).
        let tlsFailure = makeClient(MockTransport { _ in throw URLError(.secureConnectionFailed) })
        do {
            _ = try await tlsFailure.about()
            XCTFail("오류가 발생해야 합니다")
        } catch let error as DriveError {
            XCTAssertEqual(error, .transportFailed(code: URLError.Code.secureConnectionFailed.rawValue))
            XCTAssertEqual(error.diagnosticSummary, "transportFailed(urlError -1200)")
            XCTAssertTrue(error.isRetryable)
            XCTAssertFalse(error.localizedDescription.contains("연결할 수 없습니다"))
        } catch {
            XCTFail("DriveError가 아닙니다")
        }
    }

    func testCancelledTransportIsNotReportedAsError() async {
        let cancelled = makeClient(MockTransport { _ in throw URLError(.cancelled) })
        do {
            _ = try await cancelled.about()
            XCTFail("오류가 발생해야 합니다")
        } catch is CancellationError {
            // 취소는 실패 기록에 남기지 않도록 CancellationError로 올라옵니다.
        } catch {
            XCTFail("CancellationError가 아닙니다: \(error)")
        }
    }
}
