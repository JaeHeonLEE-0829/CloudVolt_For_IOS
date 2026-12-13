import Foundation
import VaultCore
#if canImport(LocalAuthentication)
    import LocalAuthentication
#endif

/// 생체 인증 종류입니다.
public enum BiometricKind: Equatable, Sendable {
    case faceID
    case touchID
    case none

    /// 화면에 보여줄 한국어 이름입니다.
    public var koreanTitle: String {
        switch self {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .none: "생체 인증"
        }
    }
}

/// 생체 인증 오류입니다. 실패 사유만 담고 민감정보는 담지 않습니다.
public enum BiometricLockError: Error, Equatable, Sendable, LocalizedError {
    /// 사용자가 인증을 취소했습니다.
    case cancelled
    /// 인증에 실패했습니다(얼굴·지문 불일치 등).
    case authenticationFailed
    /// 이 기기에서 생체 인증을 사용할 수 없습니다.
    case notAvailable
    /// 등록된 얼굴·지문이 없습니다.
    case notEnrolled
    /// 실패가 반복돼 생체 인증이 잠겼습니다.
    case lockout
    /// 이 플랫폼에서는 생체 인증을 사용할 수 없습니다.
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            "본인 확인을 취소했어요."
        case .authenticationFailed:
            "본인 확인에 실패했어요. 다시 시도해 주세요."
        case .notAvailable:
            "이 기기에서는 Face ID나 Touch ID를 사용할 수 없어요."
        case .notEnrolled:
            "등록된 얼굴이나 지문이 없어요. 기기 설정에서 먼저 등록해 주세요."
        case .lockout:
            "본인 확인이 여러 번 실패해 잠겼어요. 기기 암호로 먼저 잠금을 풀어 주세요."
        case .unsupportedPlatform:
            "이 플랫폼에서는 생체 인증을 사용할 수 없어요."
        }
    }
}

/// `LocalAuthentication` 기반 생체 잠금 어댑터입니다.
///
/// 코어 `BiometricAuthenticating` 경계를 구현합니다. `LAContext`는
/// `Sendable`이 아니므로 보관하지 않고 인증할 때마다 새로 만듭니다.
/// 생체 인증이 막히면 기기 암호로 넘어갈 수 있도록
/// `.deviceOwnerAuthentication` 정책을 씁니다. 앱 `Info.plist`에
/// `NSFaceIDUsageDescription`(한국어)이 있어야 Face ID를 쓸 수 있습니다.
public struct BiometricLockAdapter: BiometricAuthenticating {
    public init() {}

    /// 이 기기에서 쓸 수 있는 생체 인증 종류입니다.
    public var biometryKind: BiometricKind {
        #if canImport(LocalAuthentication)
            let context = LAContext()
            var error: NSError?
            guard context.canEvaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                error: &error
            ) else {
                return .none
            }
            switch context.biometryType {
            case .faceID:
                return .faceID
            case .touchID:
                return .touchID
            default:
                return .none
            }
        #else
            return .none
        #endif
    }

    /// 생체 인증(또는 기기 암호 폴백)을 사용할 수 있는지 여부입니다.
    public var isBiometryAvailable: Bool {
        #if canImport(LocalAuthentication)
            let context = LAContext()
            var error: NSError?
            return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
        #else
            return false
        #endif
    }

    /// 본인 확인을 요청합니다. 성공하면 `true`, 실패하면 한국어 오류를 던집니다.
    public func authenticate(reason: String) async throws -> Bool {
        #if canImport(LocalAuthentication)
            let context = LAContext()
            context.localizedCancelTitle = "취소"
            var policyError: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
                throw Self.mapError(policyError)
            }
            let localizedReason = reason.isEmpty
                ? "CloudVault 잠금을 풀기 위해 본인 확인이 필요해요."
                : reason
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
                context.evaluatePolicy(
                    .deviceOwnerAuthentication,
                    localizedReason: localizedReason
                ) { success, error in
                    if success {
                        continuation.resume(returning: true)
                    } else {
                        continuation.resume(throwing: Self.mapError(error))
                    }
                }
            }
        #else
            _ = reason
            throw BiometricLockError.unsupportedPlatform
        #endif
    }

    #if canImport(LocalAuthentication)
        /// `LAError`를 한국어 오류로 바꿉니다. 원본 설명은 노출하지 않습니다.
        static func mapError(_ error: Error?) -> BiometricLockError {
            guard let error else { return .authenticationFailed }
            let code = LAError.Code(rawValue: (error as NSError).code)
            switch code {
            case .userCancel, .systemCancel, .appCancel, .userFallback:
                return .cancelled
            case .biometryNotAvailable:
                return .notAvailable
            case .biometryNotEnrolled:
                return .notEnrolled
            case .biometryLockout:
                return .lockout
            default:
                return .authenticationFailed
            }
        }
    #endif
}
