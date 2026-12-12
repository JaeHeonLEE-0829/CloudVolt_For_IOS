import Foundation
import VaultCore

/// AppAuth, Keychain, 생체 인증 같은 Apple 전용 구현은 M2 이후 이 패키지에 격리합니다.
/// M0에서는 외부 의존성을 추가하지 않고 경계와 상수만 고정합니다.
public enum VaultAppleAdaptersModule {
    public static let appGroupIdentifier = VaultCoreModule.appGroupIdentifier
    public static let keychainAccessibilityDescription = "AfterFirstUnlockThisDeviceOnly"
}

public protocol OAuthAuthorizing: Sendable {
    func authorize() async throws
}

public enum VaultAppleAdapterError: Error, Equatable, Sendable {
    case notImplementedYet
}
