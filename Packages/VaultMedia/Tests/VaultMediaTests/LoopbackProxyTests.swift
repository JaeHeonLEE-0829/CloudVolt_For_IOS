import Foundation
import VaultMedia
import XCTest

final class LoopbackProxyTests: XCTestCase {
    // MARK: - 토큰

    func testTokenGenerationAndMatching() {
        let token = LoopbackStreamTokenValue.make()
        XCTAssertTrue(token.isWellFormed)
        XCTAssertEqual(token.hexValue.count, 64)
        XCTAssertTrue(token.matches(candidate: token.hexValue))
        XCTAssertFalse(token.matches(candidate: String(repeating: "0", count: 64)))
        XCTAssertFalse(token.matches(candidate: "짧은토큰"))
        XCTAssertNotEqual(
            LoopbackStreamTokenValue.make().hexValue,
            LoopbackStreamTokenValue.make().hexValue
        )
    }

    func testTokenPathRoundTrip() throws {
        let token = LoopbackStreamTokenValue.make()
        let path = token.path(fileName: "영화 파일.mkv")
        XCTAssertTrue(path.hasPrefix("/stream/\(token.hexValue)/"))
        // 항목 ID는 경로에 노출되지 않습니다.
        XCTAssertFalse(path.contains("drive-id"))
        let parsed = try XCTUnwrap(LoopbackStreamTokenValue.parse(path: path))
        XCTAssertEqual(parsed.token, token.hexValue)
        XCTAssertEqual(parsed.fileName, "영화 파일.mkv")
        XCTAssertTrue(token.matches(candidate: parsed.token))
    }

    func testTokenPathRejectsMalformedPaths() {
        XCTAssertNil(LoopbackStreamTokenValue.parse(path: "/stream/only-token"))
        XCTAssertNil(LoopbackStreamTokenValue.parse(path: "/other/a/b"))
        XCTAssertNil(LoopbackStreamTokenValue.parse(path: "/"))
        let token = LoopbackStreamTokenValue.make()
        XCTAssertNil(LoopbackStreamTokenValue.parse(path: "/stream/\(token.hexValue)/"))
        XCTAssertNil(LoopbackStreamTokenValue.parse(path: "/stream/not-a-token/file.mp4"))
    }

    func testStreamRegistry() {
        var registry = LoopbackStreamRegistry()
        XCTAssertNil(registry.itemID(forFileName: "영화.mkv"))
        registry.register(itemID: "id-1", fileName: "영화.mkv")
        XCTAssertEqual(registry.itemID(forFileName: "영화.mkv"), "id-1")
        // 같은 파일명을 다시 등록하면 최신 항목으로 교체됩니다.
        registry.register(itemID: "id-2", fileName: "영화.mkv")
        XCTAssertEqual(registry.itemID(forFileName: "영화.mkv"), "id-2")
        registry.removeAll()
        XCTAssertNil(registry.itemID(forFileName: "영화.mkv"))
    }

    // MARK: - Range 파서

    func testByteRangeParser() {
        XCTAssertEqual(ByteRangeParser.parse(header: nil, totalSize: 100), .full)
        XCTAssertEqual(
            ByteRangeParser.parse(header: "bytes=0-99", totalSize: 100),
            .range(0 ..< 100)
        )
        XCTAssertEqual(
            ByteRangeParser.parse(header: "bytes=10-", totalSize: 100),
            .range(10 ..< 100)
        )
        XCTAssertEqual(
            ByteRangeParser.parse(header: "bytes=-25", totalSize: 100),
            .range(75 ..< 100)
        )
        // 끝 위치는 전체 크기로 잘립니다.
        XCTAssertEqual(
            ByteRangeParser.parse(header: "bytes=90-999", totalSize: 100),
            .range(90 ..< 100)
        )
        // 접미 길이가 전체보다 크면 전체 구간입니다.
        XCTAssertEqual(
            ByteRangeParser.parse(header: "bytes=-500", totalSize: 100),
            .range(0 ..< 100)
        )
    }

    func testByteRangeParserUnsatisfiableAndInvalid() {
        XCTAssertEqual(
            ByteRangeParser.parse(header: "bytes=100-", totalSize: 100),
            .unsatisfiable
        )
        XCTAssertEqual(
            ByteRangeParser.parse(header: "bytes=0-", totalSize: 0),
            .unsatisfiable
        )
        XCTAssertEqual(
            ByteRangeParser.parse(header: "bytes=50-40", totalSize: 100),
            .invalid
        )
        XCTAssertEqual(
            ByteRangeParser.parse(header: "bytes=0-1,3-4", totalSize: 100),
            .invalid
        )
        XCTAssertEqual(
            ByteRangeParser.parse(header: "items=0-1", totalSize: 100),
            .invalid
        )
        XCTAssertEqual(
            ByteRangeParser.parse(header: "bytes=abc-def", totalSize: 100),
            .invalid
        )
    }

    // MARK: - 요청 파서

    func testRequestParser() throws {
        let head = "GET /stream/token/id/movie.mkv HTTP/1.1\r\n"
            + "Host: 127.0.0.1:1234\r\n"
            + "Range: bytes=100-199\r\n"
            + "\r\n"
        let request = try XCTUnwrap(LoopbackProxyRequest.parse(head: head))
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/stream/token/id/movie.mkv")
        XCTAssertEqual(request.rangeHeader, "bytes=100-199")
        XCTAssertFalse(request.isHead)
    }

    func testRequestParserStripsQueryAndDetectsHead() throws {
        let head = "HEAD /stream/t/i/f.mp4?x=1 HTTP/1.1\r\n\r\n"
        let request = try XCTUnwrap(LoopbackProxyRequest.parse(head: head))
        XCTAssertEqual(request.path, "/stream/t/i/f.mp4")
        XCTAssertTrue(request.isHead)
        XCTAssertNil(request.rangeHeader)
    }

    func testRequestParserRejectsMalformed() {
        XCTAssertNil(LoopbackProxyRequest.parse(head: "깨진 요청\r\n\r\n"))
        XCTAssertNil(LoopbackProxyRequest.parse(head: "GET http://evil.example/ HTTP/1.1\r\n\r\n"))
        XCTAssertNil(LoopbackProxyRequest.parse(head: ""))
    }

    // MARK: - 응답 빌더

    func testPartialContentResponse() {
        let response = LoopbackProxyResponse.partialContent(
            contentType: "video/x-matroska",
            range: 100 ..< 200,
            totalSize: 1_000,
            body: Data(repeating: 0, count: 100)
        )
        XCTAssertEqual(response.statusCode, 206)
        let head = String(bytes: response.serializedHead(), encoding: .utf8) ?? ""
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 206 Partial Content\r\n"))
        XCTAssertTrue(head.contains("Content-Range: bytes 100-199/1000\r\n"))
        XCTAssertTrue(head.contains("Content-Length: 100\r\n"))
        XCTAssertTrue(head.contains("Accept-Ranges: bytes\r\n"))
        XCTAssertTrue(head.hasSuffix("\r\n\r\n"))
        XCTAssertEqual(response.serialized().count, response.serializedHead().count + 100)
    }

    func testOKResponse() {
        let response = LoopbackProxyResponse.ok(
            contentType: "video/mp4",
            contentLength: 42
        )
        XCTAssertEqual(response.statusCode, 200)
        let head = String(bytes: response.serializedHead(), encoding: .utf8) ?? ""
        XCTAssertTrue(head.contains("Content-Length: 42\r\n"))
        XCTAssertFalse(head.contains("Content-Range"))
    }

    func testUnauthorizedResponseDoesNotLeakTokenOrPath() {
        let token = LoopbackStreamTokenValue.make()
        let response = LoopbackProxyResponse.unauthorized()
        XCTAssertEqual(response.statusCode, 401)
        let serialized = String(bytes: response.serialized(), encoding: .utf8) ?? ""
        XCTAssertFalse(serialized.contains(token.hexValue))
        XCTAssertFalse(serialized.contains("/stream/"))
    }

    func testNotFoundAndMethodNotAllowed() {
        XCTAssertEqual(LoopbackProxyResponse.notFound().statusCode, 404)
        XCTAssertEqual(LoopbackProxyResponse.methodNotAllowed().statusCode, 405)
    }

    func testRangeNotSatisfiableResponse() {
        let response = LoopbackProxyResponse.rangeNotSatisfiable(totalSize: 1_000)
        XCTAssertEqual(response.statusCode, 416)
        let head = String(bytes: response.serializedHead(), encoding: .utf8) ?? ""
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 416 Range Not Satisfiable\r\n"))
        XCTAssertTrue(head.contains("Content-Range: bytes */1000\r\n"))
    }
}
