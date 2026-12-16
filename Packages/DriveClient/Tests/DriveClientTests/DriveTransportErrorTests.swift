import DriveClient
import Foundation
import XCTest
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// 전송 오류 분류 테스트입니다(이슈 #28).
final class DriveTransportErrorTests: XCTestCase {
    private struct StubTokenProvider: DriveAccessTokenProviding {
        func accessToken() async throws -> String {
            "dummy-token"
        }
    }

    /// 항상 같은 오류를 던지는 전송입니다.
    private struct ThrowingTransport: DriveHTTPTransport {
        let error: URLError

        func send(_: DriveHTTPRequest) async throws -> DriveHTTPResponse {
            throw error
        }
    }

    private func makeClient(throwing code: URLError.Code) -> DriveClient {
        DriveClient(
            tokenProvider: StubTokenProvider(),
            transport: ThrowingTransport(error: URLError(code)),
            sleep: { _ in }
        )
    }

    /// 온라인인데 보안 연결이 실패한 경우는 원래 코드를 남깁니다.
    func testSecureConnectionFailureKeepsCode() async {
        do {
            _ = try await makeClient(throwing: .secureConnectionFailed).about()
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

    /// 취소는 실패 기록에 남기지 않도록 CancellationError로 올라옵니다.
    func testCancelledTransportIsNotReportedAsError() async {
        do {
            _ = try await makeClient(throwing: .cancelled).about()
            XCTFail("오류가 발생해야 합니다")
        } catch is CancellationError {
            // 기대한 결과입니다.
        } catch {
            XCTFail("CancellationError가 아닙니다: \(error)")
        }
    }
}
