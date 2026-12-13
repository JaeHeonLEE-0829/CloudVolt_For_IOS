import Foundation
import VaultAppleAdapters
import XCTest

final class GoogleOAuthConfigurationTests: XCTestCase {
    private let clientID = "123456789012-abcdefghijklmnop.apps.googleusercontent.com"

    func testReversedClientIDAndRedirectURI() {
        let configuration = GoogleOAuthConfiguration(clientID: clientID)
        XCTAssertEqual(
            configuration.reversedClientID,
            "com.googleusercontent.apps.123456789012-abcdefghijklmnop"
        )
        XCTAssertEqual(
            configuration.callbackURLScheme,
            "com.googleusercontent.apps.123456789012-abcdefghijklmnop"
        )
        XCTAssertEqual(
            configuration.redirectURI,
            "com.googleusercontent.apps.123456789012-abcdefghijklmnop:/oauth2redirect"
        )
        XCTAssertEqual(
            configuration.scopeParameter,
            "https://www.googleapis.com/auth/drive"
        )
        XCTAssertFalse(configuration.isPlaceholder)
    }

    func testInitFromReversedClientID() {
        let configuration = GoogleOAuthConfiguration(
            reversedClientID: "com.googleusercontent.apps.123456789012-abcdefghijklmnop"
        )
        XCTAssertEqual(configuration.clientID, clientID)
    }

    func testPlaceholderDetection() {
        XCTAssertTrue(GoogleOAuthConfiguration(clientID: "").isPlaceholder)
        XCTAssertTrue(GoogleOAuthConfiguration(clientID: "   ").isPlaceholder)
        XCTAssertTrue(
            GoogleOAuthConfiguration(
                reversedClientID: "com.googleusercontent.apps.placeholder"
            ).isPlaceholder
        )
        XCTAssertFalse(GoogleOAuthConfiguration(clientID: clientID).isPlaceholder)
    }

    func testMaskedClientID() {
        let masked = GoogleOAuthConfiguration(clientID: clientID).maskedClientID
        XCTAssertEqual(masked, "123456….apps.googleusercontent.com")
        XCTAssertFalse(masked.contains("abcdefghijklmnop"))
        XCTAssertEqual(
            GoogleOAuthConfiguration(clientID: "").maskedClientID,
            "설정되지 않음"
        )
        XCTAssertEqual(
            GoogleOAuthConfiguration(clientID: "short").maskedClientID,
            "••••"
        )
    }
}

final class PKCETests: XCTestCase {
    /// RFC 7636 부록 B 고정 벡터입니다.
    func testChallengeFixedVector() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(
            PKCE.codeChallenge(for: verifier),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
    }

    func testBase64URLEncoding() {
        // 0xFB 0xFF는 표준 base64로 "+/8="입니다.
        XCTAssertEqual(PKCE.base64URLEncodedString(Data([0xFB, 0xFF])), "-_8")
        XCTAssertEqual(PKCE.base64URLEncodedString(Data()), "")
    }

    func testGeneratedVerifierAndState() throws {
        let pair = try PKCE.makePair()
        XCTAssertEqual(pair.codeVerifier.count, 86)
        XCTAssertEqual(pair.codeChallengeMethod, "S256")
        XCTAssertEqual(pair.codeChallenge, PKCE.codeChallenge(for: pair.codeVerifier))
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
        )
        XCTAssertTrue(pair.codeVerifier.unicodeScalars.allSatisfy(allowed.contains))
        let state = try PKCE.makeState()
        XCTAssertEqual(state.count, 43)
        XCTAssertNotEqual(try PKCE.makeState(), state)
    }

    func testInvalidByteCount() {
        XCTAssertThrowsError(try PKCE.makeCodeVerifier(byteCount: 8)) { error in
            XCTAssertEqual(error as? PKCEError, .invalidByteCount)
        }
    }
}

final class GoogleOAuthRequestTests: XCTestCase {
    private let configuration = GoogleOAuthConfiguration(
        clientID: "123456789012-abcdefghijklmnop.apps.googleusercontent.com"
    )

    func testAuthorizationURLQuery() throws {
        let builder = GoogleOAuthRequestBuilder(configuration: configuration)
        let url = try XCTUnwrap(
            builder.authorizationURL(codeChallenge: "challenge-value", state: "state-value")
        )
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, "accounts.google.com")
        XCTAssertEqual(components.path, "/o/oauth2/v2/auth")
        let query = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(query["client_id"], configuration.clientID)
        XCTAssertEqual(query["redirect_uri"], configuration.redirectURI)
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["scope"], "https://www.googleapis.com/auth/drive")
        XCTAssertEqual(query["code_challenge"], "challenge-value")
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["state"], "state-value")
        XCTAssertEqual(query["access_type"], "offline")
    }

    func testTokenExchangeRequestFormBody() throws {
        let builder = GoogleOAuthRequestBuilder(configuration: configuration)
        let request = builder.tokenExchangeRequest(
            code: "auth code+1",
            codeVerifier: "verifier-value"
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://oauth2.googleapis.com/token")
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "Content-Type"),
            "application/x-www-form-urlencoded"
        )
        let body = try XCTUnwrap(String(data: request.httpBody ?? Data(), encoding: .utf8))
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("code=auth%20code%2B1"))
        XCTAssertTrue(body.contains("code_verifier=verifier-value"))
        XCTAssertTrue(body.contains("client_id=\(configuration.clientID)"))
        XCTAssertTrue(body.contains("redirect_uri="))
        XCTAssertFalse(body.contains("client_secret"))
    }

    func testTokenRefreshRequestFormBody() throws {
        let builder = GoogleOAuthRequestBuilder(configuration: configuration)
        let request = builder.tokenRefreshRequest(refreshToken: "refresh/value")
        let body = try XCTUnwrap(String(data: request.httpBody ?? Data(), encoding: .utf8))
        XCTAssertTrue(body.contains("grant_type=refresh_token"))
        XCTAssertTrue(body.contains("refresh_token=refresh%2Fvalue"))
    }

    func testParseCallbackSuccess() throws {
        let builder = GoogleOAuthRequestBuilder(configuration: configuration)
        let url = try XCTUnwrap(
            URL(string: "\(configuration.redirectURI)?code=abc123&state=expected")
        )
        XCTAssertEqual(try builder.parseCallback(url: url, expectedState: "expected"), "abc123")
    }

    func testParseCallbackStateMismatch() throws {
        let builder = GoogleOAuthRequestBuilder(configuration: configuration)
        let url = try XCTUnwrap(
            URL(string: "\(configuration.redirectURI)?code=abc123&state=other")
        )
        XCTAssertThrowsError(try builder.parseCallback(url: url, expectedState: "expected")) {
            XCTAssertEqual($0 as? GoogleOAuthError, .stateMismatch)
        }
    }

    func testParseCallbackError() throws {
        let builder = GoogleOAuthRequestBuilder(configuration: configuration)
        let url = try XCTUnwrap(
            URL(string: "\(configuration.redirectURI)?error=access_denied&state=expected")
        )
        XCTAssertThrowsError(try builder.parseCallback(url: url, expectedState: "expected")) {
            XCTAssertEqual($0 as? GoogleOAuthError, .authorizationFailed("access_denied"))
        }
    }
}

final class GoogleTokenResponseTests: XCTestCase {
    func testDecodeSuccess() throws {
        let json = """
        {
          "access_token": "dummy-access-token",
          "expires_in": 3599,
          "refresh_token": "dummy-refresh-token",
          "scope": "https://www.googleapis.com/auth/drive",
          "token_type": "Bearer"
        }
        """
        let response = try GoogleTokenResponse.decode(
            data: Data(json.utf8),
            statusCode: 200
        )
        XCTAssertEqual(response.accessToken, "dummy-access-token")
        XCTAssertEqual(response.expiresIn, 3_599)
        let now = Date(timeIntervalSince1970: 1_000_000)
        let tokenSet = response.tokenSet(now: now)
        XCTAssertEqual(tokenSet.refreshToken, "dummy-refresh-token")
        XCTAssertEqual(tokenSet.expiresAt, now.addingTimeInterval(3_599))
        XCTAssertFalse(tokenSet.isExpired(now: now))
        XCTAssertTrue(tokenSet.isExpired(now: now.addingTimeInterval(3_600)))
        XCTAssertTrue(tokenSet.isExpired(now: now.addingTimeInterval(3_550), leeway: 60))
    }

    func testDecodeErrorExposesOnlyErrorCode() {
        let json = """
        {"error": "invalid_grant", "error_description": "Token has been expired or revoked."}
        """
        XCTAssertThrowsError(
            try GoogleTokenResponse.decode(data: Data(json.utf8), statusCode: 400)
        ) { error in
            XCTAssertEqual(
                error as? GoogleOAuthError,
                .tokenRequestFailed(statusCode: 400, errorCode: "invalid_grant")
            )
        }
    }

    func testDecodeInvalidBody() {
        XCTAssertThrowsError(
            try GoogleTokenResponse.decode(data: Data("not json".utf8), statusCode: 200)
        ) { error in
            XCTAssertEqual(error as? GoogleOAuthError, .invalidTokenResponse)
        }
    }

    func testRefreshPreservesRefreshToken() async throws {
        let configuration = GoogleOAuthConfiguration(
            clientID: "123456789012-abcdefghijklmnop.apps.googleusercontent.com"
        )
        let now = Date(timeIntervalSince1970: 2_000_000)
        let client = GoogleOAuthTokenClient(
            configuration: configuration,
            transport: { _ in
                let json = """
                {"access_token": "new-access", "expires_in": 3600, "token_type": "Bearer"}
                """
                return (Data(json.utf8), 200)
            },
            now: { now }
        )
        let current = OAuthTokenSet(
            accessToken: "old-access",
            refreshToken: "keep-this-refresh",
            expiresAt: now,
            scope: nil
        )
        let refreshed = try await client.refresh(current)
        XCTAssertEqual(refreshed.accessToken, "new-access")
        XCTAssertEqual(refreshed.refreshToken, "keep-this-refresh")
        XCTAssertEqual(refreshed.expiresAt, now.addingTimeInterval(3_600))
    }

    func testRefreshWithoutRefreshTokenThrows() async {
        let configuration = GoogleOAuthConfiguration(
            clientID: "123456789012-abcdefghijklmnop.apps.googleusercontent.com"
        )
        let client = GoogleOAuthTokenClient(
            configuration: configuration,
            transport: { _ in (Data(), 200) }
        )
        let current = OAuthTokenSet(
            accessToken: "old-access",
            refreshToken: nil,
            expiresAt: Date(),
            scope: nil
        )
        do {
            _ = try await client.refresh(current)
            XCTFail("missingRefreshToken 오류가 필요합니다")
        } catch {
            XCTAssertEqual(error as? GoogleOAuthError, .missingRefreshToken)
        }
    }
}
