import DriveClient
import Foundation
import XCTest
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private struct DiagnosticTokenProvider: DriveAccessTokenProviding {
    struct Failure: Error {}
    var fails = false

    func accessToken() async throws -> String {
        if fails {
            throw Failure()
        }
        return "dummy-token"
    }
}

private struct DiagnosticTransport: DriveHTTPTransport {
    let respond: @Sendable () throws -> DriveHTTPResponse

    func send(_: DriveHTTPRequest) async throws -> DriveHTTPResponse {
        try respond()
    }
}

private final class FailureRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [DriveRequestFailure] = []

    var lines: [String] {
        lock.withLock { recorded.map { "\($0.kind.rawValue) \($0.attempts) \($0.detail ?? "-")" } }
    }

    func record(_ failure: DriveRequestFailure) {
        lock.withLock { recorded.append(failure) }
    }
}

/// 이슈 #28 진단 식별자 테스트입니다.
final class DriveErrorDiagnosticTests: XCTestCase {
    /// 이슈 #28: 진단 로그에 남길 안정 식별자가 케이스와 HTTP 상태를
    /// 구분하고, 비밀값·식별자를 담지 않는지 확인합니다.
    func testDiagnosticSummaryDistinguishesCases() {
        XCTAssertEqual(DriveError.networkUnavailable.diagnosticSummary, "networkUnavailable")
        XCTAssertEqual(
            DriveError.transportFailed(code: -1_200).diagnosticSummary,
            "transportFailed(urlError -1200)"
        )
        XCTAssertEqual(
            DriveError.connectionInterrupted.diagnosticSummary,
            "connectionInterrupted"
        )
        XCTAssertEqual(DriveError.unauthorized.diagnosticSummary, "unauthorized(401)")
        XCTAssertEqual(
            DriveError.serverError(statusCode: 503, retryAfterSeconds: nil).diagnosticSummary,
            "serverError(503)"
        )
        XCTAssertEqual(
            DriveError.unexpectedStatus(statusCode: 400).diagnosticSummary,
            "unexpectedStatus(400)"
        )
        XCTAssertEqual(
            DriveError.rateLimited(retryAfterSeconds: 30).diagnosticSummary,
            "rateLimited(429)"
        )
    }

    /// 최종 실패마다 종류·시도 횟수·상태가 한 번만 전달되고, 파일 ID와 본문은 빠지는지 봅니다.
    func testFinalFailuresReportKindAttemptsAndStatus() async {
        let recorder = FailureRecorder()
        func client(
            failsToken: Bool = false,
            _ respond: @escaping @Sendable () throws -> DriveHTTPResponse
        ) -> DriveClient {
            DriveClient(
                tokenProvider: DiagnosticTokenProvider(fails: failsToken),
                transport: DiagnosticTransport(respond: respond),
                sleep: { _ in },
                onFailure: { recorder.record($0) }
            )
        }
        let forbidden = client {
            let body = #"{"error":{"message":"secret-name.txt","errors":[{"reason":"insufficientFilePermissions"}]}}"#
            return DriveHTTPResponse(statusCode: 403, body: Data(body.utf8))
        }
        let unavailable = client {
            let body = #"{"error":{"errors":[{"reason":"secret name.txt"}]}}"#
            return DriveHTTPResponse(statusCode: 503, body: Data(body.utf8))
        }
        let timedOut = client { throw URLError(.timedOut) }

        _ = try? await unavailable.listFiles()
        _ = try? await forbidden.fileMetadata(id: "secret-id")
        _ = try? await timedOut.download(fileID: "secret-id")
        _ = try? await forbidden.beginResumableUpload(name: "secret-name", totalSize: 1)
        _ = try? await forbidden.createFolder(name: "secret-name")
        _ = try? await forbidden.copyFile(fileID: "secret-id")
        _ = try? await forbidden.trash(fileID: "secret-id")
        _ = try? await forbidden.deletePermanently(fileID: "secret-id")
        _ = try? await forbidden.changesStartPageToken()
        _ = try? await forbidden.about()
        _ = try? await client(failsToken: true) { DriveHTTPResponse(statusCode: 200) }.about()

        let denied = "HTTP 403 insufficientFilePermissions"
        XCTAssertEqual(recorder.lines, [
            "list 3 HTTP 503",
            "metadata 1 \(denied)",
            "download 3 \(URLError.errorDomain) -1001",
            "upload 1 \(denied)",
            "create 1 \(denied)",
            "copy 1 \(denied)",
            "update 1 \(denied)",
            "delete 1 \(denied)",
            "changes 1 \(denied)",
            "about 1 \(denied)",
            "token 1 -",
        ])
    }

    func testCancelledRequestsAreNotReported() async {
        let recorder = FailureRecorder()
        let client = DriveClient(
            tokenProvider: DiagnosticTokenProvider(),
            transport: DiagnosticTransport { throw URLError(.cancelled) },
            onFailure: { recorder.record($0) }
        )
        do {
            _ = try await client.about()
            XCTFail("오류가 발생해야 합니다")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(recorder.lines.isEmpty)
    }
}
