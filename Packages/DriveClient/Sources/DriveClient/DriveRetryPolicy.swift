import Foundation

/// 멱등한 읽기 요청(GET)의 자동 재시도 정책입니다.
///
/// 폴더가 수백 개인 보관함은 목록 조회 요청이 수백 번 나가므로, 요청
/// 하나가 일시적으로 실패해도 전체 불러오기가 처음부터 다시 시작하지
/// 않도록 지수 백오프로 재시도합니다. 쓰기 요청은 중복 생성 위험이 있어
/// 재시도하지 않습니다.
public struct DriveRetryPolicy: Equatable, Sendable {
    /// 첫 시도까지 포함한 최대 시도 횟수입니다.
    public var maxAttempts: Int
    /// 첫 재시도 전 대기 시간(초)입니다. 이후 두 배씩 늘어납니다.
    public var baseDelaySeconds: TimeInterval
    /// 대기 시간 상한(초)입니다. 서버 `Retry-After`도 이 값으로 자릅니다.
    public var maxDelaySeconds: TimeInterval

    public init(
        maxAttempts: Int = 3,
        baseDelaySeconds: TimeInterval = 0.5,
        maxDelaySeconds: TimeInterval = 30
    ) {
        self.maxAttempts = max(1, maxAttempts)
        self.baseDelaySeconds = max(0, baseDelaySeconds)
        self.maxDelaySeconds = max(0, maxDelaySeconds)
    }

    /// `attempt`(1부터 시작하는 실패한 시도 번호) 뒤 대기 시간입니다.
    func delay(afterAttempt attempt: Int, error: DriveError) -> TimeInterval {
        let backoff = baseDelaySeconds * pow(2, Double(max(0, attempt - 1)))
        return min(maxDelaySeconds, max(backoff, error.retryAfter ?? 0))
    }
}
