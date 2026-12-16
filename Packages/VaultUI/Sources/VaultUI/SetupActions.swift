import Foundation
import VaultCrypto

/// 초기 설정 액션에서 사용자에게 그대로 보여줄 수 있는 한국어 오류입니다.
/// 비밀번호·토큰 같은 민감정보는 오류 메시지에 절대 포함하지 않습니다.
public enum SetupActionError: Error, Equatable, Sendable, LocalizedError {
    /// 실제 어댑터가 아직 연결되지 않은 액션을 실행했을 때의 오류입니다.
    case notConnected(String)
    /// 복구키트 텍스트를 해석하지 못했을 때의 오류입니다.
    case invalidRecoveryKit
    /// 비밀번호 자동 생성에 실패했을 때의 오류입니다.
    case passwordGenerationFailed
    /// 입력한 비밀번호로 이미 있는 보관함을 열지 못할 때의 오류입니다.
    case vaultPasswordMismatch

    public var errorDescription: String? {
        switch self {
        case let .notConnected(message):
            message
        case .invalidRecoveryKit:
            "복구키트 내용을 읽지 못했어요. 비밀번호(password)와 보조 비밀번호(password2) 줄이 있는지 확인해 주세요."
        case .passwordGenerationFailed:
            "비밀번호를 자동으로 만들지 못했어요. 잠시 후 다시 시도하거나 직접 입력해 주세요."
        case .vaultPasswordMismatch:
            "Google Drive에 이미 보관함이 있는데 이 비밀번호로는 열리지 않아요. "
                + "'복구 키트로 복원'을 고르고 PC 앱에서 저장한 복구 키트를 붙여넣어 주세요. "
                + "비밀번호는 저장하지 않았고, 보관함 파일도 그대로 있어요."
        }
    }
}

/// 초기 설정 화면이 바깥 세상과 닿는 지점을 클로저로 주입받는 구조입니다.
///
/// 실제 Google OAuth, 파일 저장, MEGA 연결은 부모 통합 단계에서
/// `VaultAppleAdapters` 등의 어댑터가 이 클로저들을 채워 넣습니다.
/// 기본값(`unconnected`)은 실제 계정 없이도 화면이 동작하되, 연결이 필요한
/// 액션에서는 한국어로 미연결 오류를 보여줍니다. 프리뷰와 테스트에서는
/// `mock`을 사용합니다.
public struct SetupActions: Sendable {
    /// Client ID로 Google 로그인을 시작합니다. 취소 시 `CancellationError`를 던져야 합니다.
    public var login: @Sendable (String) async throws -> Void
    /// 진행 중인 로그인을 취소합니다. 이미 연결된 상태는 건드리지 않아야 합니다.
    public var cancelLogin: @Sendable () -> Void
    /// 붙여넣은 복구키트 텍스트를 해석합니다. 기본값은 로컬 파싱만 수행합니다.
    public var importRecoveryKit: @Sendable (String) async throws -> RecoveryKit
    /// 복구키트 텍스트를 사용자가 고른 안전한 곳에 저장합니다.
    /// Google Drive에는 절대 올리지 않습니다.
    public var saveRecoveryKit: @Sendable (String) async throws -> Void
    /// MEGA 계정을 연결합니다. 인자는 이메일과 2단계 인증 코드입니다.
    public var connectMega: @Sendable (String, String) async throws -> Void
    /// 설정 완료 시 보관함 비밀번호(password/password2)를 공유
    /// Keychain에 저장합니다. File Provider 익스텐션이 같은 키로 읽어
    /// 보관함을 열므로, 이 저장이 성공해야 설정 완료로 넘어갑니다.
    /// 이미 있는 보관함과 맞지 않으면 저장하지 말고
    /// `SetupActionError.vaultPasswordMismatch`를 던져야 합니다.
    /// 값은 로그·오류 메시지에 절대 포함하지 마세요.
    public var saveVaultPasswords: @Sendable (String, String) async throws -> Void

    public init(
        login: @escaping @Sendable (String) async throws -> Void = { _ in
            throw SetupActionError.notConnected(
                "아직 Google 로그인 연결이 준비되지 않았어요. 앱 업데이트 후 다시 시도해 주세요."
            )
        },
        cancelLogin: @escaping @Sendable () -> Void = {},
        importRecoveryKit: @escaping @Sendable (String) async throws -> RecoveryKit = { text in
            do {
                return try RecoveryKit.parse(text)
            } catch {
                throw SetupActionError.invalidRecoveryKit
            }
        },
        saveRecoveryKit: @escaping @Sendable (String) async throws -> Void = { _ in
            throw SetupActionError.notConnected(
                "아직 파일 저장 연결이 준비되지 않았어요. 공유 버튼으로 안전한 곳에 저장한 뒤 아래 확인을 눌러 주세요."
            )
        },
        connectMega: @escaping @Sendable (String, String) async throws -> Void = { _, _ in
            throw SetupActionError.notConnected(
                "아직 MEGA 연결이 준비되지 않았어요. 지금은 건너뛰고 나중에 설정에서 연결할 수 있어요."
            )
        },
        saveVaultPasswords: @escaping @Sendable (String, String) async throws -> Void = { _, _ in
            throw SetupActionError.notConnected(
                "보관함 비밀번호를 안전하게 저장할 연결이 아직 준비되지 않았어요. 앱 업데이트 후 다시 시도해 주세요."
            )
        }
    ) {
        self.login = login
        self.cancelLogin = cancelLogin
        self.importRecoveryKit = importRecoveryKit
        self.saveRecoveryKit = saveRecoveryKit
        self.connectMega = connectMega
        self.saveVaultPasswords = saveVaultPasswords
    }

    /// 실제 어댑터가 연결되지 않은 기본 액션입니다.
    public static var unconnected: SetupActions {
        SetupActions()
    }

    /// 프리뷰와 테스트용 목 액션입니다. 실제 계정 없이 모든 단계가 성공합니다.
    /// 복구키트 가져오기는 목에서도 실제 파서를 사용합니다.
    public static var mock: SetupActions {
        SetupActions(
            login: { _ in },
            cancelLogin: {},
            saveRecoveryKit: { _ in },
            connectMega: { _, _ in },
            saveVaultPasswords: { _, _ in }
        )
    }
}
