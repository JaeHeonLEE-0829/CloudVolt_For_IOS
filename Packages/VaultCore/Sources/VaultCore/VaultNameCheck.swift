/// 보관함 맨 위 폴더의 이름 해독 결과를 셉니다.
///
/// 이름이 해독되지 않는 항목은 목록에서 빠지므로, 저장된 비밀번호가
/// 보관함과 맞지 않으면 아무 오류 없이 빈 목록이 됩니다. 이 값으로
/// 그 경우를 가려 사용자에게 알립니다. 이름·ID 같은 식별값은 담지
/// 않고 개수만 담습니다.
public struct VaultNameCheck: Equatable, Sendable {
    /// 보관함 맨 위 폴더의 항목 수입니다.
    public var totalCount: Int
    /// 그중 이름을 해독하지 못한 항목 수입니다.
    public var undecryptableCount: Int

    public init(totalCount: Int = 0, undecryptableCount: Int = 0) {
        self.totalCount = totalCount
        self.undecryptableCount = undecryptableCount
    }

    /// 항목이 있는데 하나도 해독되지 않으면 비밀번호가 맞지 않는다고 봅니다.
    public var looksLikePasswordMismatch: Bool {
        totalCount > 0 && undecryptableCount >= totalCount
    }

    /// 진단 로그용 한 줄입니다. 개수만 남깁니다.
    public var diagnosticText: String {
        "보관함 맨 위 항목 \(totalCount)개 중 이름 해독 실패 \(undecryptableCount)개"
    }

    /// 항목 하나의 해독 결과를 더합니다.
    public mutating func record(decrypted: Bool) {
        totalCount += 1
        if !decrypted {
            undecryptableCount += 1
        }
    }
}
