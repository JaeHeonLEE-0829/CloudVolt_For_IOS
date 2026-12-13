import Foundation

/// 복호화된 평문 바이트를 구간 단위로 공급하는 경계입니다.
///
/// VaultMedia는 DriveClient에 의존하지 않습니다. 실연동(Drive Range 요청으로
/// 암호문 구간을 받아 `VaultCrypt.decryptRange`로 복호화하는 일)은 앱 계층의
/// 어댑터가 이 프로토콜을 구현해 맡습니다. 스트리밍 델리게이트와 루프백
/// 프록시는 평문이 어디서 오는지 모른 채 이 경계만 사용합니다.
public protocol MediaDataProvider: Sendable {
    /// 항목의 평문 전체 크기(바이트)를 반환합니다.
    /// 항목이 없거나 접근할 수 없으면 오류를 던집니다.
    func plainSize(itemID: String) async throws -> Int64

    /// 평문의 `range` 구간을 반환합니다.
    ///
    /// `range`는 `0 ..< plainSize` 안에 있어야 합니다. 반환 데이터 길이는
    /// 원칙적으로 `range.count`와 같아야 하며, 파일 끝에서 짧아질 수 있는
    /// 경우에도 호출 측은 실제 길이를 기준으로 처리합니다.
    func readPlainRange(itemID: String, range: Range<Int64>) async throws -> Data
}
