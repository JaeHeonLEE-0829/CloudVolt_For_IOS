import Foundation
import VaultCore
#if canImport(FileProvider)
    import FileProvider
#endif

/// File Provider 도메인 등록 오류입니다.
public enum FileProviderDomainError: Error, Equatable, Sendable, LocalizedError {
    /// 이 플랫폼에서는 File Provider를 사용할 수 없습니다.
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            "이 플랫폼에서는 파일 앱 연동을 사용할 수 없어요."
        }
    }
}

/// Apple `파일` 앱에 CloudVault 도메인을 등록·해제하는 경계입니다.
///
/// 메인 앱이 인증(로그인·보관함 열기)을 마친 뒤 `registerDomain()`을
/// 호출하면 `파일` 앱에 CloudVault 위치가 나타납니다. 로그아웃하면
/// `unregisterDomain()`으로 위치를 내립니다. 도메인 식별자는
/// 익스텐션(`CloudVaultFileProvider`)과 공유하는 고정 값입니다.
public struct FileProviderDomainRegistrar: Sendable {
    /// 도메인 식별자 원문입니다.
    public static let domainIdentifierRawValue = "local.cloudvault.domain"
    /// `파일` 앱에 보여줄 도메인 이름입니다.
    public static let domainDisplayName = "CloudVault"

    public init() {}

    /// 도메인이 이미 등록돼 있는지 확인합니다.
    public func isDomainRegistered() async throws -> Bool {
        #if canImport(FileProvider)
            let domains = try await NSFileProviderManager.domains()
            return domains.contains {
                $0.identifier.rawValue == Self.domainIdentifierRawValue
            }
        #else
            throw FileProviderDomainError.unsupportedPlatform
        #endif
    }

    /// 도메인을 등록합니다. 이미 등록돼 있으면 아무것도 하지 않습니다.
    public func registerDomain() async throws {
        #if canImport(FileProvider)
            guard try await !isDomainRegistered() else { return }
            let domain = NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(
                    rawValue: Self.domainIdentifierRawValue
                ),
                displayName: Self.domainDisplayName
            )
            try await NSFileProviderManager.add(domain)
        #else
            throw FileProviderDomainError.unsupportedPlatform
        #endif
    }

    /// 도메인을 해제합니다. 등록돼 있지 않으면 아무것도 하지 않습니다.
    public func unregisterDomain() async throws {
        #if canImport(FileProvider)
            let domains = try await NSFileProviderManager.domains()
            guard let domain = domains.first(where: {
                $0.identifier.rawValue == Self.domainIdentifierRawValue
            }) else {
                return
            }
            try await NSFileProviderManager.remove(domain)
        #else
            throw FileProviderDomainError.unsupportedPlatform
        #endif
    }
}
