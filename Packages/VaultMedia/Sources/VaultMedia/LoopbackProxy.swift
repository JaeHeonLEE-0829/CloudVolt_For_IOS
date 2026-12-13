// swiftlint:disable cyclomatic_complexity
import Foundation
import VaultCore

// 루프백 프록시의 순수 로직입니다. 소켓 코드는 `LoopbackStreamServer`에
// 격리하고, 여기서는 HTTP 요청 파싱·응답 빌드·토큰 검증만 다뤄
// Linux에서도 그대로 테스트할 수 있게 합니다.
//
// 보안 원칙: 오류 응답 본문과 헤더에 요청 경로·토큰·항목 ID를 절대
// 되돌려주지 않습니다. 토큰 비교는 상수 시간으로 수행합니다.

/// 루프백 스트리밍 세션 토큰입니다. 256비트 무작위 값을 16진수로 표현합니다.
///
/// 토큰 생성·검증·경로 형식은 VaultCore의 `LoopbackStreamToken`에 위임합니다.
/// 경로 형식은 `/stream/<토큰>/<파일명>`으로, 항목 ID(Drive fileId)를
/// URL에 노출하지 않습니다. 파일명에서 항목을 찾는 일은
/// `LoopbackStreamRegistry`가 맡습니다.
public struct LoopbackStreamTokenValue: Equatable, Sendable {
    /// 64자 16진수 토큰 문자열입니다. 로그에 남기지 마세요.
    public let hexValue: String

    public init(hexValue: String) {
        self.hexValue = hexValue
    }

    /// 시스템 난수 생성기로 새 256비트 토큰을 만듭니다.
    public static func make() -> LoopbackStreamTokenValue {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8]()
        bytes.reserveCapacity(LoopbackStreamToken.randomByteCount)
        while bytes.count < LoopbackStreamToken.randomByteCount {
            var word = generator.next()
            for _ in 0 ..< 8 where bytes.count < LoopbackStreamToken.randomByteCount {
                bytes.append(UInt8(truncatingIfNeeded: word))
                word >>= 8
            }
        }
        // 바이트 수가 정확하므로 실패하지 않지만, 실패 시에도 빈 토큰을
        // 발급하지 않도록 무작위 바이트를 직접 16진수화합니다.
        let hex = (try? LoopbackStreamToken.make(randomBytes: bytes))
            ?? bytes.map { String(format: "%02x", $0) }.joined()
        return LoopbackStreamTokenValue(hexValue: hex)
    }

    /// 형식이 올바른 토큰인지(64자 소문자 16진수) 검사합니다.
    public var isWellFormed: Bool {
        hexValue.count == LoopbackStreamToken.randomByteCount * 2
            && hexValue.allSatisfy { $0.isNumber || ("a" ... "f").contains($0) }
    }

    /// 상수 시간 비교로 후보 토큰이 이 토큰과 같은지 검사합니다.
    public func matches(candidate: String) -> Bool {
        LoopbackStreamToken.isValid(candidate, expected: hexValue)
    }

    /// 이 토큰으로 파일을 가리키는 프록시 경로를 만듭니다.
    public func path(fileName: String) -> String {
        LoopbackStreamToken.path(token: hexValue, fileName: fileName)
    }

    /// 프록시 경로를 토큰과 파일명으로 분해합니다.
    /// 형식이 맞지 않으면 `nil`입니다. 토큰 일치 여부는 검사하지 않습니다.
    public static func parse(path: String) -> (token: String, fileName: String)? {
        LoopbackStreamToken.parse(path: path)
    }
}

/// 파일명 → 항목 ID 매핑입니다.
///
/// 프록시 URL에는 항목 ID를 넣지 않으므로, URL을 발급할 때 서버가 이
/// 레지스트리에 등록해 두고 요청이 오면 파일명으로 항목을 찾습니다.
/// 같은 파일명을 다시 등록하면 최신 항목으로 교체됩니다. VLCKit 폴백은
/// 한 번에 한 항목을 재생하는 용도라 이 단순한 정책을 택했습니다.
public struct LoopbackStreamRegistry: Sendable {
    private var itemIDsByFileName: [String: String] = [:]

    public init() {}

    /// 파일명을 항목에 연결합니다.
    public mutating func register(itemID: String, fileName: String) {
        itemIDsByFileName[fileName] = itemID
    }

    /// 파일명에 연결된 항목 ID를 찾습니다. 등록되지 않았으면 `nil`입니다.
    public func itemID(forFileName fileName: String) -> String? {
        itemIDsByFileName[fileName]
    }

    /// 모든 등록을 지웁니다. 서버 정지 시 호출하세요.
    public mutating func removeAll() {
        itemIDsByFileName.removeAll()
    }
}

/// 경로 세그먼트 퍼센트 인코딩/디코딩입니다.
enum LoopbackPathCodec {
    static func encodeSegment(_ segment: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    static func decodeSegment(_ segment: String) -> String? {
        segment.removingPercentEncoding
    }
}

/// `Range` 헤더 파싱 결과입니다.
public enum ByteRangeParseResult: Equatable, Sendable {
    /// Range 헤더가 없어 전체를 보내야 합니다.
    case full
    /// 유효한 단일 구간입니다.
    case range(Range<Int64>)
    /// 구간이 전체 크기를 벗어나 416으로 답해야 합니다.
    case unsatisfiable
    /// 해석할 수 없는 헤더입니다. RFC 9110에 따라 무시하고 전체를 보냅니다.
    case invalid
}

/// 단일 구간 `Range: bytes=...` 헤더 파서입니다.
///
/// VaultCore의 `HTTPRangeParser`는 만족 불가 구간도 `nil`(전체 응답)로
/// 뭉개지만, 프록시는 416을 구분해 답해야 하므로 이 파서를 따로 둡니다.
/// 다중 구간(`bytes=0-1,3-4`)은 지원하지 않으며 `.invalid`로 취급해
/// 전체 응답으로 폴백합니다.
public enum ByteRangeParser {
    public static func parse(header: String?, totalSize: Int64) -> ByteRangeParseResult {
        guard let header else { return .full }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return .invalid }
        let spec = trimmed.dropFirst("bytes=".count)
            .trimmingCharacters(in: .whitespaces)
        guard !spec.contains(",") else { return .invalid }
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .invalid }
        let startText = parts[0].trimmingCharacters(in: .whitespaces)
        let endText = parts[1].trimmingCharacters(in: .whitespaces)

        if startText.isEmpty {
            // 접미 구간: 마지막 N바이트.
            guard let suffixLength = Int64(endText), suffixLength > 0 else {
                return .invalid
            }
            guard totalSize > 0 else { return .unsatisfiable }
            let start = max(0, totalSize - suffixLength)
            return .range(start ..< totalSize)
        }

        guard let start = Int64(startText), start >= 0 else { return .invalid }
        guard start < totalSize else { return .unsatisfiable }
        if endText.isEmpty {
            return .range(start ..< totalSize)
        }
        guard let end = Int64(endText), end >= start else { return .invalid }
        let clampedEnd = min(end, totalSize - 1)
        return .range(start ..< (clampedEnd + 1))
    }
}

/// 루프백 프록시가 받은 HTTP 요청의 머리 부분입니다.
public struct LoopbackProxyRequest: Equatable, Sendable {
    public let method: String
    /// 쿼리 문자열을 제외한 경로입니다(퍼센트 인코딩 유지).
    public let path: String
    /// 소문자 키로 정규화한 헤더입니다.
    public let headers: [String: String]

    public init(method: String, path: String, headers: [String: String]) {
        self.method = method
        self.path = path
        self.headers = headers
    }

    public var rangeHeader: String? { headers["range"] }
    public var isHead: Bool { method == "HEAD" }

    /// `\r\n\r\n`로 끝나는 요청 머리 문자열을 파싱합니다.
    /// 요청 라인이 깨졌으면 `nil`입니다.
    public static func parse(head: String) -> LoopbackProxyRequest? {
        let lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let fields = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count == 3, fields[2].hasPrefix("HTTP/") else { return nil }
        let method = String(fields[0]).uppercased()
        var target = String(fields[1])
        if let queryStart = target.firstIndex(of: "?") {
            target = String(target[..<queryStart])
        }
        guard target.hasPrefix("/") else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                headers[name] = value
            }
        }
        return LoopbackProxyRequest(method: method, path: target, headers: headers)
    }

    /// 바이트 버퍼에서 요청 머리를 파싱합니다. UTF-8이 아니면 `nil`입니다.
    public static func parse(data: Data) -> LoopbackProxyRequest? {
        guard let head = String(data: data, encoding: .utf8) else { return nil }
        return parse(head: head)
    }
}

/// 루프백 프록시 HTTP 응답입니다. 머리 직렬화와 본문을 분리해
/// 큰 본문은 서버가 블록 단위로 흘려보낼 수 있게 합니다.
public struct LoopbackProxyResponse: Sendable {
    public let statusCode: Int
    public let headers: [(name: String, value: String)]
    public let body: Data

    public init(statusCode: Int, headers: [(name: String, value: String)], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    private var reasonPhrase: String {
        switch statusCode {
        case 200: "OK"
        case 206: "Partial Content"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 416: "Range Not Satisfiable"
        default: "Error"
        }
    }

    /// 상태 라인과 헤더만 직렬화합니다(마지막 빈 줄 포함).
    public func serializedHead() -> Data {
        var text = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\n"
        for header in headers {
            text += "\(header.name): \(header.value)\r\n"
        }
        text += "\r\n"
        return Data(text.utf8)
    }

    /// 머리와 본문을 합쳐 직렬화합니다.
    public func serialized() -> Data {
        serializedHead() + body
    }

    private static func baseHeaders(
        contentType: String,
        contentLength: Int64
    ) -> [(name: String, value: String)] {
        [
            (name: "Content-Type", value: contentType),
            (name: "Content-Length", value: String(contentLength)),
            (name: "Accept-Ranges", value: "bytes"),
            (name: "Cache-Control", value: "no-store"),
            (name: "Connection", value: "close"),
        ]
    }

    /// 200 전체 응답입니다. 본문을 따로 흘려보낼 때는 `body`를 비우고
    /// `contentLength`만 실제 크기로 지정하세요.
    public static func ok(
        contentType: String,
        contentLength: Int64,
        body: Data = Data()
    ) -> LoopbackProxyResponse {
        LoopbackProxyResponse(
            statusCode: 200,
            headers: baseHeaders(contentType: contentType, contentLength: contentLength),
            body: body
        )
    }

    /// 206 부분 응답입니다.
    public static func partialContent(
        contentType: String,
        range: Range<Int64>,
        totalSize: Int64,
        body: Data = Data()
    ) -> LoopbackProxyResponse {
        var headers = baseHeaders(
            contentType: contentType,
            contentLength: range.upperBound - range.lowerBound
        )
        headers.append((
            name: "Content-Range",
            value: "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(totalSize)"
        ))
        return LoopbackProxyResponse(statusCode: 206, headers: headers, body: body)
    }

    /// 401 응답입니다. 경로·토큰을 본문에 노출하지 않습니다.
    public static func unauthorized() -> LoopbackProxyResponse {
        error(statusCode: 401, message: "인증이 필요해요.")
    }

    /// 404 응답입니다. 어떤 항목을 찾았는지 노출하지 않습니다.
    public static func notFound() -> LoopbackProxyResponse {
        error(statusCode: 404, message: "찾을 수 없어요.")
    }

    /// 405 응답입니다.
    public static func methodNotAllowed() -> LoopbackProxyResponse {
        error(statusCode: 405, message: "지원하지 않는 요청이에요.")
    }

    /// 416 응답입니다. `Content-Range: bytes */전체크기`를 포함합니다.
    public static func rangeNotSatisfiable(totalSize: Int64) -> LoopbackProxyResponse {
        let body = Data("요청한 구간을 보낼 수 없어요.".utf8)
        var headers = baseHeaders(
            contentType: "text/plain; charset=utf-8",
            contentLength: Int64(body.count)
        )
        headers.append((name: "Content-Range", value: "bytes */\(totalSize)"))
        return LoopbackProxyResponse(statusCode: 416, headers: headers, body: body)
    }

    private static func error(statusCode: Int, message: String) -> LoopbackProxyResponse {
        let body = Data(message.utf8)
        return LoopbackProxyResponse(
            statusCode: statusCode,
            headers: baseHeaders(
                contentType: "text/plain; charset=utf-8",
                contentLength: Int64(body.count)
            ),
            body: body
        )
    }
}

// swiftlint:enable cyclomatic_complexity
