import DriveClient
import Foundation
import XCTest

final class DriveClientChildrenTests: XCTestCase {
    private struct StubTokenProvider: DriveAccessTokenProviding {
        func accessToken() async throws -> String {
            "dummy-token"
        }
    }

    /// 50개 묶음에는 첫 항목을, 나머지 묶음에는 Drive가 가끔 주는 잘못된 빈 결과를 돌려줍니다.
    private final class StubTransport: DriveHTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var queries: [String] = []

        var requestCount: Int {
            lock.withLock { queries.count }
        }

        func send(_ request: DriveHTTPRequest) async throws -> DriveHTTPResponse {
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "q" }?.value ?? ""
            lock.withLock { queries.append(query) }
            let json = if query.contains("('f0' in parents or ") {
                #"{"files":[{"id":"a","name":"a","mimeType":"text/plain","parents":["f0"]}]}"#
            } else if query.contains("('f50' in parents)") {
                #"{"files":[{"id":"b","name":"b","mimeType":"text/plain","parents":["f50"]}]}"#
            } else {
                #"{"files":[]}"#
            }
            return DriveHTTPResponse(statusCode: 200, headers: [:], body: Data(json.utf8))
        }
    }

    func testGroupsFoldersAndRechecksEmptyGroups() async throws {
        let transport = StubTransport()
        let client = DriveClient(tokenProvider: StubTokenProvider(), transport: transport)
        let files = try await client.listChildren(ofFolderIDs: (0 ..< 52).map { "f\($0)" })
        XCTAssertEqual(Set(files.map(\.id)), ["a", "b"])
        // 50개 묶음 하나, 2개 묶음 하나, 그 2개를 하나씩 다시 확인한 요청 둘입니다.
        XCTAssertEqual(transport.requestCount, 4)
    }
}
