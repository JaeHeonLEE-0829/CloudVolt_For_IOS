import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// 주입 가능한 HTTP 요청 값 타입입니다. 테스트에서는 Mock 전송으로 교체합니다.
public struct DriveHTTPRequest: Equatable, Sendable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }

    /// 대소문자를 구분하지 않고 헤더 값을 찾습니다.
    public func header(forField field: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(field) == .orderedSame }?.value
    }
}

/// 주입 가능한 HTTP 응답 값 타입입니다.
public struct DriveHTTPResponse: Equatable, Sendable {
    public var statusCode: Int
    public var headers: [String: String]
    public var body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    /// 대소문자를 구분하지 않고 헤더 값을 찾습니다.
    public func header(forField field: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(field) == .orderedSame }?.value
    }
}

/// HTTP 전송 계층 추상화입니다. Linux 테스트에서는 Mock 구현을 주입합니다.
public protocol DriveHTTPTransport: Sendable {
    func send(_ request: DriveHTTPRequest) async throws -> DriveHTTPResponse
}

/// `URLSession` 기반 기본 전송 구현입니다.
public struct URLSessionDriveHTTPTransport: DriveHTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: DriveHTTPRequest) async throws -> DriveHTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        for (field, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        urlRequest.httpBody = request.body

        let session = session
        return try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: urlRequest) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let httpResponse = response as? HTTPURLResponse else {
                    continuation.resume(throwing: DriveError.invalidResponse)
                    return
                }
                var headers: [String: String] = [:]
                for (field, value) in httpResponse.allHeaderFields {
                    if let field = field as? String, let value = value as? String {
                        headers[field] = value
                    }
                }
                continuation.resume(
                    returning: DriveHTTPResponse(
                        statusCode: httpResponse.statusCode,
                        headers: headers,
                        body: data ?? Data()
                    )
                )
            }
            task.resume()
        }
    }
}
