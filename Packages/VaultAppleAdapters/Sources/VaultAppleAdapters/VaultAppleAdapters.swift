import Foundation
import VaultCore

/// Tier 2 Apple 전용 어댑터 패키지입니다.
///
/// 의존성 결정(M2): `AppAuth-iOS`와 `KeychainAccess` 같은 외부 패키지를
/// 추가하지 않습니다. Linux 개발 환경에서는 검증할 수 없고, SPM 네트워크
/// fetch와 Objective-C 의존성이 macOS CI 실패 위험을 키우기 때문입니다.
/// 대신 `ASWebAuthenticationSession` 기반 자체 PKCE 구현과 Security
/// 프레임워크 직접 Keychain 구현을 이 패키지 안에 둡니다.
public enum VaultAppleAdaptersModule {
    public static let appGroupIdentifier = VaultCoreModule.appGroupIdentifier
    public static let keychainAccessibilityDescription = "AfterFirstUnlockThisDeviceOnly"
    /// Keychain 항목의 기본 서비스 이름입니다.
    public static let keychainService = "local.cloudvault"
}
