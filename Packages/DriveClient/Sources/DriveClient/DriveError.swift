import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Google Drive API 오류 분류입니다.
///
/// 오류 메시지에는 액세스 토큰, 파일 ID, 서버 응답 본문을 절대 포함하지 않습니다.
public enum DriveError: Error, Equatable, Sendable, LocalizedError {
    /// 401 또는 인증 오류. 재로그인이 필요합니다.
    case unauthorized
    /// 권한 부족 등 재시도로 해결되지 않는 403.
    case forbidden
    /// 429 또는 403 rate limit 계열. 잠시 뒤 재시도할 수 있습니다.
    case rateLimited(retryAfterSeconds: TimeInterval?)
    /// 404. 항목이 없거나 접근할 수 없습니다.
    case notFound
    /// Drive 저장 공간 부족.
    case storageQuotaExceeded
    /// 5xx 서버 오류. 재시도할 수 있습니다.
    case serverError(statusCode: Int, retryAfterSeconds: TimeInterval?)
    /// 그 밖의 예상하지 못한 HTTP 상태 코드.
    case unexpectedStatus(statusCode: Int)
    /// 네트워크 연결 실패 등 전송 계층 오류.
    case networkUnavailable
    /// 연결은 있었지만 요청이 중간에 끊긴 전송 계층 오류(시간 초과·연결 끊김 등).
    case connectionInterrupted
    /// 응답 형식이 예상과 다릅니다(예: 업로드 세션 주소 누락).
    case invalidResponse
    /// 응답 JSON을 해석하지 못했습니다.
    case decodingFailed
    /// 요청 자체가 올바르지 않습니다.
    case invalidRequest
    /// 오프라인도 끊김도 아닌 그 밖의 전송 오류입니다(이슈 #28).
    /// `code`는 `URLError` 코드(예: -1200 보안 연결 실패)이고, URLError가
    /// 아닌 오류는 0입니다. 기존 NSError 코드가 바뀌지 않도록 맨 뒤에 둡니다.
    case transportFailed(code: Int)

    /// 진단 로그용 안정 식별자입니다(이슈 #28).
    ///
    /// `NSError` 코드만으로는 케이스를 알 수 없어(선언 순서에 의존),
    /// 케이스 이름과 HTTP 상태만 담습니다. 토큰·파일 ID·응답 본문은
    /// 포함하지 않으므로 마스킹 없이 로그에 남겨도 안전합니다.
    public var diagnosticSummary: String {
        switch self {
        case .unauthorized:
            "unauthorized(401)"
        case .forbidden:
            "forbidden(403)"
        case .rateLimited:
            "rateLimited(429)"
        case .notFound:
            "notFound(404)"
        case .storageQuotaExceeded:
            "storageQuotaExceeded(403)"
        case let .serverError(statusCode, _):
            "serverError(\(statusCode))"
        case let .unexpectedStatus(statusCode):
            "unexpectedStatus(\(statusCode))"
        case .networkUnavailable:
            "networkUnavailable"
        case .connectionInterrupted:
            "connectionInterrupted"
        case .invalidResponse:
            "invalidResponse"
        case .decodingFailed:
            "decodingFailed"
        case .invalidRequest:
            "invalidRequest"
        case let .transportFailed(code):
            "transportFailed(urlError \(code))"
        }
    }

    /// 자동 재시도가 의미 있는 오류인지 여부입니다.
    public var isRetryable: Bool {
        switch self {
        case .rateLimited, .serverError, .networkUnavailable, .connectionInterrupted, .transportFailed:
            true
        default:
            false
        }
    }

    /// 서버가 알려 준 재시도 대기 시간(초)입니다. 없으면 `nil`입니다.
    public var retryAfter: TimeInterval? {
        switch self {
        case let .rateLimited(retryAfterSeconds), let .serverError(_, retryAfterSeconds):
            retryAfterSeconds
        default:
            nil
        }
    }

    /// 대응하는 HTTP 상태 코드입니다. 전송/해석 오류는 `nil`입니다.
    public var statusCode: Int? {
        switch self {
        case .unauthorized:
            401
        case .forbidden, .storageQuotaExceeded:
            403
        case .rateLimited:
            429
        case .notFound:
            404
        case let .serverError(statusCode, _), let .unexpectedStatus(statusCode):
            statusCode
        case .networkUnavailable, .connectionInterrupted, .invalidResponse, .decodingFailed, .invalidRequest,
             .transportFailed:
            nil
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            "Google Drive 로그인이 만료되었습니다. 다시 로그인해 주세요."
        case .forbidden:
            "Google Drive에 접근할 권한이 없습니다."
        case .rateLimited:
            "Google Drive 요청이 너무 많습니다. 잠시 후 다시 시도해 주세요."
        case .notFound:
            "Google Drive에서 해당 항목을 찾을 수 없습니다."
        case .storageQuotaExceeded:
            "Google Drive 저장 공간이 부족합니다."
        case .serverError:
            "Google Drive 서버에 일시적인 문제가 발생했습니다. 잠시 후 다시 시도해 주세요."
        case .unexpectedStatus:
            "Google Drive 요청을 처리하지 못했습니다."
        case .networkUnavailable:
            "네트워크에 연결할 수 없습니다. 연결 상태를 확인해 주세요."
        case .connectionInterrupted:
            "요청이 중간에 끊겼습니다. 다시 시도해 주세요."
        case .invalidResponse, .decodingFailed:
            "Google Drive 응답을 해석하지 못했습니다."
        case .invalidRequest:
            "Google Drive 요청이 올바르지 않습니다."
        case let .transportFailed(code):
            "Google Drive에 연결하지 못했습니다(오류 \(code)). 잠시 후 다시 시도해 주세요."
        }
    }

    /// 전송 계층 오류를 분류합니다. 원문에는 주소 등이 섞일 수 있어 코드만 봅니다.
    ///
    /// 기기가 오프라인인 경우(`networkUnavailable`)와 연결이 중간에 끊긴
    /// 경우(`connectionInterrupted`)를 구분해, 온라인인데 끊긴 상황을
    /// "연결 안 됨"으로 안내하지 않습니다. 취소는 호출 쪽에서
    /// `CancellationError`로 따로 처리합니다.
    ///
    /// 예전에는 오프라인이 아닌 오류까지 모두 `networkUnavailable`로 묶어,
    /// 온라인인데도 "네트워크 없음"으로 보이고 진단 로그에 원인이 남지
    /// 않았습니다(이슈 #28). 이제 진짜 오프라인 코드만 `networkUnavailable`로
    /// 보고, 나머지는 원래 코드를 담은 `transportFailed`로 남깁니다.
    static func classify(transportError error: Error) -> DriveError {
        guard let urlError = error as? URLError else {
            return .transportFailed(code: 0)
        }
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
            return .networkUnavailable
        case .networkConnectionLost, .timedOut, .cannotConnectToHost:
            return .connectionInterrupted
        default:
            return .transportFailed(code: urlError.errorCode)
        }
    }

    /// HTTP 응답을 오류로 분류합니다. 응답 본문은 reason 판정에만 쓰고 노출하지 않습니다.
    static func classify(response: DriveHTTPResponse) -> DriveError {
        let reason = googleErrorReason(in: response.body)
        let retryAfter = retryAfterSeconds(from: response)

        if reason == "storageQuotaExceeded" {
            return .storageQuotaExceeded
        }
        let rateLimitReasons: Set = [
            "userRateLimitExceeded", "rateLimitExceeded", "quotaExceeded", "dailyLimitExceeded",
        ]
        if let reason, rateLimitReasons.contains(reason) {
            return .rateLimited(retryAfterSeconds: retryAfter)
        }
        if reason == "authError" {
            return .unauthorized
        }
        if reason == "notFound" {
            return .notFound
        }

        switch response.statusCode {
        case 401:
            return .unauthorized
        case 403:
            return .forbidden
        case 404:
            return .notFound
        case 429:
            return .rateLimited(retryAfterSeconds: retryAfter)
        case 500 ... 599:
            return .serverError(statusCode: response.statusCode, retryAfterSeconds: retryAfter)
        default:
            return .unexpectedStatus(statusCode: response.statusCode)
        }
    }

    private static func googleErrorReason(in body: Data) -> String? {
        guard let decoded = try? JSONDecoder().decode(GoogleErrorBody.self, from: body) else {
            return nil
        }
        if let reason = decoded.error?.errors?.first?.reason {
            return reason
        }
        // v3 일부 오류는 reason 대신 status(예: RESOURCE_EXHAUSTED)로 내려옵니다.
        switch decoded.error?.status {
        case "RESOURCE_EXHAUSTED":
            return "rateLimitExceeded"
        case "UNAUTHENTICATED":
            return "authError"
        case "NOT_FOUND":
            return "notFound"
        case "PERMISSION_DENIED":
            return "insufficientPermissions"
        default:
            return nil
        }
    }

    private static func retryAfterSeconds(from response: DriveHTTPResponse) -> TimeInterval? {
        guard let value = response.header(forField: "Retry-After")?
            .trimmingCharacters(in: .whitespaces), !value.isEmpty
        else {
            return nil
        }
        if let seconds = TimeInterval(value) {
            return max(0, seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else {
            return nil
        }
        return max(0, date.timeIntervalSinceNow)
    }
}

private struct GoogleErrorBody: Decodable {
    let error: GoogleErrorDetail?
}

private struct GoogleErrorDetail: Decodable {
    let errors: [GoogleErrorEntry]?
    let status: String?
}

private struct GoogleErrorEntry: Decodable {
    let reason: String?
}
