import Foundation

/// Google OAuth 오류입니다. 토큰 값이나 Client Secret은 담지 않습니다.
public enum GoogleOAuthError: Error, Equatable, Sendable, LocalizedError {
    /// Client ID가 비어 있거나 자리표시자입니다.
    case placeholderClientID
    /// 사용자가 인증 화면을 취소했습니다. 기존 연결 보존은 호출자 몫입니다.
    case cancelled
    /// 이미 인증이 진행 중입니다.
    case authorizationInProgress
    /// 콜백 URL 형식이 올바르지 않습니다.
    case invalidCallback
    /// 콜백의 state가 요청과 다릅니다(CSRF 방지).
    case stateMismatch
    /// Google이 콜백으로 오류 코드를 돌려줬습니다(예: access_denied).
    case authorizationFailed(String)
    /// 토큰 엔드포인트가 오류를 돌려줬습니다. errorCode는 예: invalid_grant.
    case tokenRequestFailed(statusCode: Int, errorCode: String?)
    /// 토큰 응답을 해석할 수 없습니다.
    case invalidTokenResponse
    /// 네트워크 오류입니다. 값은 URLError 코드입니다.
    case networkFailed(Int)
    /// 인증 화면을 표시할 창을 찾을 수 없습니다.
    case presentationUnavailable
    /// 갱신에 필요한 Refresh Token이 없습니다.
    case missingRefreshToken
    /// 저장된 토큰이 없습니다. 먼저 로그인이 필요합니다.
    case noStoredToken
    /// 저장된 토큰 데이터를 해석할 수 없습니다.
    case invalidStoredToken
    /// 이 플랫폼에서는 지원하지 않습니다.
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case .placeholderClientID:
            "Google Client ID가 아직 설정되지 않았습니다. 설정에서 본인의 iOS OAuth Client ID를 입력해 주세요."
        case .cancelled:
            "Google 로그인이 취소되었습니다."
        case .authorizationInProgress:
            "이미 Google 로그인이 진행 중입니다."
        case .invalidCallback:
            "Google 로그인 응답을 확인할 수 없습니다. 다시 시도해 주세요."
        case .stateMismatch:
            "Google 로그인 응답 검증에 실패했습니다. 다시 시도해 주세요."
        case let .authorizationFailed(code):
            "Google 로그인이 거부되었습니다. (오류: \(code))"
        case let .tokenRequestFailed(statusCode, errorCode):
            if let errorCode {
                "Google 토큰 요청에 실패했습니다. (HTTP \(statusCode), 오류: \(errorCode))"
            } else {
                "Google 토큰 요청에 실패했습니다. (HTTP \(statusCode))"
            }
        case .invalidTokenResponse:
            "Google 토큰 응답을 해석할 수 없습니다. 다시 로그인해 주세요."
        case let .networkFailed(code):
            "네트워크 오류로 Google 로그인에 실패했습니다. (코드: \(code))"
        case .presentationUnavailable:
            "로그인 화면을 표시할 창을 찾을 수 없습니다."
        case .missingRefreshToken:
            "저장된 Refresh Token이 없어 토큰을 갱신할 수 없습니다. 다시 로그인해 주세요."
        case .noStoredToken:
            "저장된 Google 로그인 정보가 없습니다. 먼저 로그인해 주세요."
        case .invalidStoredToken:
            "저장된 Google 로그인 정보를 해석할 수 없습니다. 다시 로그인해 주세요."
        case .unsupportedPlatform:
            "이 플랫폼에서는 Google 로그인을 지원하지 않습니다."
        }
    }
}

/// 사용자 본인의 Google iOS OAuth Client ID 설정입니다(PRD 2.4).
///
/// 실제 Client Secret은 iOS 타입 클라이언트에 존재하지 않으며, 이 타입도
/// 비밀 값을 보관하지 않습니다. Client ID 자체는 비밀이 아니지만 진단
/// 화면에서는 `maskedClientID`만 노출합니다.
public struct GoogleOAuthConfiguration: Equatable, Sendable {
    /// 데스크톱 `scope=drive`와 동일한 전체 Drive 스코프입니다.
    public static let driveScope = "https://www.googleapis.com/auth/drive"
    /// 빌드 설정 자리표시자(`com.googleusercontent.apps.placeholder`)의 핵심 부분입니다.
    public static let placeholderMarker = "placeholder"

    public let clientID: String
    public let scopes: [String]

    public init(clientID: String, scopes: [String] = [GoogleOAuthConfiguration.driveScope]) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.scopes = scopes
    }

    /// 뒤집힌 Client ID(`com.googleusercontent.apps.<id>`)에서 설정을 만듭니다.
    /// `project.yml`의 `CLOUDVAULT_OAUTH_REVERSED_CLIENT_ID` 주입 경로용입니다.
    public init(
        reversedClientID: String,
        scopes: [String] = [GoogleOAuthConfiguration.driveScope]
    ) {
        let trimmed = reversedClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(clientID: Self.unreversed(trimmed), scopes: scopes)
    }

    /// 점으로 구분된 구성 요소를 뒤집은 Client ID입니다.
    /// 예: `123-abc.apps.googleusercontent.com` → `com.googleusercontent.apps.123-abc`
    public var reversedClientID: String {
        Self.reversed(clientID)
    }

    /// `ASWebAuthenticationSession` 콜백 URL 스킴입니다.
    public var callbackURLScheme: String {
        reversedClientID
    }

    /// Google iOS 클라이언트 표준 리다이렉트 URI입니다.
    public var redirectURI: String {
        "\(reversedClientID):/oauth2redirect"
    }

    /// 공백으로 연결한 스코프 파라미터입니다.
    public var scopeParameter: String {
        scopes.joined(separator: " ")
    }

    /// 비어 있거나 자리표시자인 Client ID인지 여부입니다.
    public var isPlaceholder: Bool {
        clientID.isEmpty
            || clientID.lowercased().contains(Self.placeholderMarker)
    }

    /// 화면·진단 표시용 마스킹 Client ID입니다. 전체 값을 노출하지 않습니다.
    public var maskedClientID: String {
        guard !isPlaceholder else { return "설정되지 않음" }
        let suffix = ".apps.googleusercontent.com"
        if clientID.hasSuffix(suffix) {
            let head = clientID.dropLast(suffix.count)
            return "\(head.prefix(6))…\(suffix)"
        }
        guard clientID.count > 8 else { return "••••" }
        return "\(clientID.prefix(4))…\(clientID.suffix(4))"
    }

    private static func reversed(_ value: String) -> String {
        value.split(separator: ".", omittingEmptySubsequences: false)
            .reversed()
            .joined(separator: ".")
    }

    private static func unreversed(_ value: String) -> String {
        // 이미 일반 Client ID 형태면 그대로 둡니다.
        if value.hasSuffix(".apps.googleusercontent.com") {
            return value
        }
        return reversed(value)
    }
}
