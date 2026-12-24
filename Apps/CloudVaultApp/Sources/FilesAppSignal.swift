@preconcurrency import FileProvider
import VaultAppleAdapters

/// 앱에서 보관함을 바꾼 뒤 `파일` 앱이 바뀐 것을 다시 묻게 합니다.
enum FilesAppSignal {
    /// - Parameter reimports: 숨김을 풀어 Drive의 변경 목록에 없는 항목이 다시 생겼을 때 켭니다.
    static func send(reimports: Bool = false) {
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(
                rawValue: FileProviderDomainRegistrar.domainIdentifierRawValue
            ),
            displayName: FileProviderDomainRegistrar.domainDisplayName
        )
        // 복제형 확장에서는 작업 집합만 알림을 받습니다. 도메인이 없으면 아무 일도 하지 않습니다.
        let manager = NSFileProviderManager(for: domain)
        manager?.signalEnumerator(for: .workingSet) { _ in }
        if reimports {
            manager?.reimportItems(below: .rootContainer) { _ in }
        }
    }
}
