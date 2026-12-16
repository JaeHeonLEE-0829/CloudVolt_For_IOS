import DriveClient
import XCTest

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
}
