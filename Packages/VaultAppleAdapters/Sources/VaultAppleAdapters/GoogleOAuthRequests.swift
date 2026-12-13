import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Google OAuth 인증 URL과 토큰 요청을 조립하는 순수 헬퍼입니다.
public struct GoogleOAuthRequestBuilder: Sendable {
    public static let authorizationEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let tokenEndpoint = "https://oauth2.googleapis.com/token"

    public let configuration: GoogleOAuthConfiguration

    public init(configuration: GoogleOAuthConfiguration) {
        self.configuration = configuration
    }

    /// `ASWebAuthenticationSession`으로 열 인증 URL입니다.
    public func authorizationURL(codeChallenge: String, state: String) -> URL? {
        var components = URLComponents(string: Self.authorizationEndpoint)
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: configuration.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: configuration.scopeParameter),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            // Refresh Token 발급을 보장하기 위해 오프라인 접근과 동의 화면을 명시합니다.
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        return components?.url
    }

    /// 인증 코드를 토큰으로 교환하는 요청입니다.
    public func tokenExchangeRequest(code: String, codeVerifier: String) -> URLRequest {
        makeTokenRequest(parameters: [
            ("code", code),
            ("client_id", configuration.clientID),
            ("redirect_uri", configuration.redirectURI),
            ("grant_type", "authorization_code"),
            ("code_verifier", codeVerifier),
        ])
    }

    /// Refresh Token으로 Access Token을 갱신하는 요청입니다.
    public func tokenRefreshRequest(refreshToken: String) -> URLRequest {
        makeTokenRequest(parameters: [
            ("client_id", configuration.clientID),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
        ])
    }

    /// 콜백 URL을 검증하고 인증 코드를 꺼냅니다.
    /// state가 다르면 코드를 사용하지 않고 오류를 던집니다.
    public func parseCallback(url: URL, expectedState: String) throws -> String {
        guard url.scheme?.lowercased() == configuration.callbackURLScheme.lowercased() else {
            throw GoogleOAuthError.invalidCallback
        }
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(for name: String) -> String? {
            queryItems.first { $0.name == name }?.value
        }
        if let errorCode = value(for: "error"), !errorCode.isEmpty {
            throw GoogleOAuthError.authorizationFailed(errorCode)
        }
        guard value(for: "state") == expectedState else {
            throw GoogleOAuthError.stateMismatch
        }
        guard let code = value(for: "code"), !code.isEmpty else {
            throw GoogleOAuthError.invalidCallback
        }
        return code
    }

    private func makeTokenRequest(parameters: [(String, String)]) -> URLRequest {
        // 토큰 엔드포인트 URL은 상수라 항상 유효합니다.
        var request = URLRequest(url: URL(string: Self.tokenEndpoint)!)
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = Self.formEncodedBody(parameters: parameters)
        return request
    }

    /// `application/x-www-form-urlencoded` 본문을 만듭니다.
    public static func formEncodedBody(parameters: [(String, String)]) -> Data {
        let encoded = parameters
            .map { "\(percentEncoded($0.0))=\(percentEncoded($0.1))" }
            .joined(separator: "&")
        return Data(encoded.utf8)
    }

    private static func percentEncoded(_ value: String) -> String {
        // RFC 3986 비예약 문자만 그대로 두고 나머지는 모두 인코딩합니다.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// Google 토큰 엔드포인트 응답입니다.
public struct GoogleTokenResponse: Decodable, Equatable, Sendable {
    public let accessToken: String
    public let expiresIn: Int
    public let refreshToken: String?
    public let scope: String?
    public let tokenType: String

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
        case tokenType = "token_type"
    }

    /// 응답을 토큰 묶음으로 바꿉니다. 갱신 응답에 Refresh Token이 없으면
    /// 기존 값을 유지합니다(Google은 보통 갱신 때 새 값을 주지 않습니다).
    public func tokenSet(now: Date = Date(), preservingRefreshToken: String? = nil) -> OAuthTokenSet {
        OAuthTokenSet(
            accessToken: accessToken,
            refreshToken: refreshToken ?? preservingRefreshToken,
            expiresAt: now.addingTimeInterval(TimeInterval(expiresIn)),
            scope: scope,
            tokenType: tokenType
        )
    }

    /// HTTP 상태와 본문으로 응답을 디코딩합니다.
    /// 오류 본문에서는 오류 코드만 꺼내고 설명·토큰 값은 노출하지 않습니다.
    public static func decode(data: Data, statusCode: Int) throws -> GoogleTokenResponse {
        guard (200 ..< 300).contains(statusCode) else {
            throw GoogleOAuthError.tokenRequestFailed(
                statusCode: statusCode,
                errorCode: errorCode(from: data)
            )
        }
        do {
            return try JSONDecoder().decode(GoogleTokenResponse.self, from: data)
        } catch {
            throw GoogleOAuthError.invalidTokenResponse
        }
    }

    private static func errorCode(from data: Data) -> String? {
        struct ErrorBody: Decodable {
            let error: String?
        }
        return try? JSONDecoder().decode(ErrorBody.self, from: data).error
    }
}

/// 토큰 엔드포인트 호출 경계입니다. 테스트에서는 스텁으로 교체합니다.
/// 반환값은 (본문, HTTP 상태 코드)입니다.
public typealias OAuthHTTPTransport = @Sendable (URLRequest) async throws -> (Data, Int)

/// 인증 코드 교환과 토큰 갱신을 수행합니다.
public struct GoogleOAuthTokenClient: Sendable {
    public let configuration: GoogleOAuthConfiguration
    private let transport: OAuthHTTPTransport
    private let now: @Sendable () -> Date

    public init(
        configuration: GoogleOAuthConfiguration,
        transport: @escaping OAuthHTTPTransport = GoogleOAuthTokenClient.urlSessionTransport,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.transport = transport
        self.now = now
    }

    public func exchangeCode(_ code: String, codeVerifier: String) async throws -> OAuthTokenSet {
        let request = GoogleOAuthRequestBuilder(configuration: configuration)
            .tokenExchangeRequest(code: code, codeVerifier: codeVerifier)
        return try await perform(request).tokenSet(now: now())
    }

    /// 기존 토큰 묶음을 갱신합니다. Refresh Token이 없으면 오류를 던집니다.
    public func refresh(_ current: OAuthTokenSet) async throws -> OAuthTokenSet {
        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
            throw GoogleOAuthError.missingRefreshToken
        }
        let request = GoogleOAuthRequestBuilder(configuration: configuration)
            .tokenRefreshRequest(refreshToken: refreshToken)
        return try await perform(request)
            .tokenSet(now: now(), preservingRefreshToken: refreshToken)
    }

    private func perform(_ request: URLRequest) async throws -> GoogleTokenResponse {
        let data: Data
        let statusCode: Int
        do {
            (data, statusCode) = try await transport(request)
        } catch let error as GoogleOAuthError {
            throw error
        } catch let error as URLError {
            throw GoogleOAuthError.networkFailed(error.code.rawValue)
        } catch {
            throw GoogleOAuthError.networkFailed(-1)
        }
        return try GoogleTokenResponse.decode(data: data, statusCode: statusCode)
    }

    /// 기본 전송 구현입니다.
    public static let urlSessionTransport: OAuthHTTPTransport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        return (data, statusCode)
    }
}
