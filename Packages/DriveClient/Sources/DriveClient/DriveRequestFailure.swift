import Foundation

/// 진단 로그에 남길 요청 종류입니다(이슈 #28). 주소에서 종류만 뽑고 파일 ID는 버립니다.
public enum DriveRequestKind: String, Equatable, Sendable {
    case list
    case metadata
    case download
    case upload
    case create
    case copy
    case update
    case delete
    case changes
    case about
    /// Drive 요청을 보내기 전에 로그인 토큰을 준비하는 단계입니다.
    case token
    case other

    init(method: String, url: URL) {
        let segments = url.path.split(separator: "/")
        if segments.contains("upload") {
            self = .upload
            return
        }
        guard let index = segments.firstIndex(where: { ["files", "changes", "about"].contains($0) }) else {
            self = .other
            return
        }
        switch (segments[index], method) {
        case ("changes", _):
            self = .changes
        case ("about", _):
            self = .about
        case (_, "POST"):
            self = segments.last == "copy" ? .copy : .create
        case (_, "PATCH"):
            self = .update
        case (_, "DELETE"):
            self = .delete
        case (_, "GET") where index == segments.count - 1:
            self = .list
        case (_, "GET"):
            self = url.query?.contains("alt=media") == true ? .download : .metadata
        default:
            self = .other
        }
    }
}

/// 재시도까지 끝난 뒤 최종 실패한 요청입니다. 주소·토큰·파일 ID·응답 본문은 담지 않습니다.
public struct DriveRequestFailure: Sendable {
    public let kind: DriveRequestKind
    /// 첫 시도까지 포함한 시도 횟수입니다.
    public let attempts: Int
    public let error: any Error
    /// 실제 HTTP 상태와 Google 오류 사유, 또는 전송 오류의 영역과 코드입니다.
    public let detail: String?
}

/// 시도 한 번의 실패입니다. 호출한 쪽에는 `error`만 전달합니다.
struct DriveAttemptFailure: Error {
    let error: any Error
    var kind: DriveRequestKind?
    var detail: String?
}

extension DriveError {
    static func diagnosticDetail(ofTransportError error: any Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code)"
    }

    static func diagnosticDetail(of response: DriveHTTPResponse) -> String {
        let status = "HTTP \(response.statusCode)"
        // 사유는 서버가 준 글자라, 정해진 영문 식별자 모양일 때만 남깁니다.
        guard let reason = googleErrorReason(in: response.body),
              reason.count <= 40, reason.allSatisfy({ $0.isASCII && $0.isLetter })
        else {
            return status
        }
        return "\(status) \(reason)"
    }
}
