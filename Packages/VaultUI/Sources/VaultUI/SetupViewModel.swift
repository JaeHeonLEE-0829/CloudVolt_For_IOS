import Foundation
import Observation
import VaultCore
import VaultCrypto

/// 4단계 초기 설정 온보딩의 뷰 모델입니다.
///
/// 단계 전이와 검증은 `VaultCore`의 `SetupStateMachine`이 담당하고, 이 모델은
/// 화면 바인딩, 주입받은 액션 실행, 한국어 오류 표시를 맡습니다.
/// 비밀번호와 복구키트 텍스트는 상태 머신 안에만 두고 로그에 남기지 않습니다.
@MainActor
@Observable
public final class SetupViewModel {
    /// 단계·입력·검증을 담은 상태 머신입니다. 변경은 이 모델의 메서드로만 합니다.
    public internal(set) var state: SetupStateMachine
    /// 액션 실패 시 화면에 보여줄 한국어 오류 메시지입니다.
    public internal(set) var errorMessage: String?
    /// 복구키트 가져오기가 한 번이라도 성공했는지 여부입니다.
    public internal(set) var recoveryKitImported = false
    /// 다음 버튼을 눌렀는데 검증에 걸린 뒤에만 검증 메시지를 보여줍니다.
    public internal(set) var showsValidationMessage = false
    /// Google 로그인 만료 상태입니다. 어댑터가 실제 토큰 상태로 갱신합니다.
    public var driveLoginExpiry: DriveLoginExpiryState
    /// 보관함 비밀번호를 공유 Keychain에 저장하는 중인지 여부입니다.
    public internal(set) var isSavingVaultPasswords = false
    /// 보관함 비밀번호 저장이 끝났는지 여부입니다. 설정 완료 콜백은
    /// 이 값이 참이 된 뒤에만 호출돼야 합니다(File Provider가 같은
    /// Keychain 값을 읽습니다).
    public internal(set) var vaultPasswordsSaved = false

    @ObservationIgnored
    let actions: SetupActions
    @ObservationIgnored
    var loginTask: Task<Void, Never>?
    @ObservationIgnored
    var loginGeneration = 0

    /// 뷰가 동기 컨텍스트에서 만들 수 있도록 초기화만 비격리로 둡니다.
    /// 저장 프로퍼티 초기화 외의 작업은 하지 않습니다.
    public init(
        state: SetupStateMachine = SetupStateMachine(),
        actions: SetupActions = .unconnected,
        driveLoginExpiry: DriveLoginExpiryState = .none
    ) {
        self.state = state
        self.actions = actions
        self.driveLoginExpiry = driveLoginExpiry
    }

    /// 프리뷰용 목 모델입니다. 실제 계정 없이 전 단계를 눌러볼 수 있습니다.
    public static var preview: SetupViewModel {
        var state = SetupStateMachine()
        state.clientID = "1234567890-abcdefghijklmnopqrstuvwxyz012345.apps.googleusercontent.com"
        return SetupViewModel(state: state, actions: .mock, driveLoginExpiry: .unknown)
    }

    // MARK: - 단계 이동

    /// 보관함 연결 방식을 고릅니다.
    public func selectMode(_ mode: SetupVaultMode) {
        state.selectMode(mode)
        errorMessage = nil
        showsValidationMessage = false
    }

    /// 검증에 통과하면 다음 단계로 넘어갑니다. 실패하면 검증 메시지를 보여줍니다.
    public func advance() {
        errorMessage = nil
        fillPasswordsFromRecoveryKitIfNeeded()
        if state.advance() {
            showsValidationMessage = false
        } else {
            showsValidationMessage = true
        }
    }

    /// 이전 단계로 돌아갑니다. 입력한 값과 연결 상태는 유지됩니다.
    public func goBack() {
        errorMessage = nil
        showsValidationMessage = false
        _ = state.goBack()
    }

    /// MEGA 연결을 건너뛰고 설정을 마칩니다.
    public func skipMega() {
        errorMessage = nil
        state.skipMega()
        finishMegaStepIfNeeded()
    }

    /// 처음부터 다시 설정합니다. 프리뷰와 다시 보기 용도입니다.
    public func reset() {
        cancelLogin()
        state = SetupStateMachine()
        errorMessage = nil
        recoveryKitImported = false
        showsValidationMessage = false
        isSavingVaultPasswords = false
        vaultPasswordsSaved = false
    }

    /// 설정이 완료됐으면 보관함 비밀번호를 공유 Keychain에 저장합니다.
    ///
    /// 이미 저장했거나 완료 전이면 아무것도 하지 않고 현재 저장 여부를
    /// 돌려줍니다. 실패하면 한국어 오류를 표시하고 `false`를 돌려주므로,
    /// 화면은 완료 콜백을 미루고 다시 시도 버튼을 보여줄 수 있습니다.
    @discardableResult
    public func persistVaultPasswordsIfNeeded() async -> Bool {
        guard isCompleted, !vaultPasswordsSaved, !isSavingVaultPasswords else {
            return vaultPasswordsSaved
        }
        isSavingVaultPasswords = true
        defer { isSavingVaultPasswords = false }
        do {
            try await actions.saveVaultPasswords(state.password, state.password2)
            vaultPasswordsSaved = true
            errorMessage = nil
            return true
        } catch SetupActionError.vaultPasswordMismatch {
            // 같은 값으로 다시 시도해도 소용없으므로 입력 단계로 돌아갑니다.
            state.step = .vaultChoice
            state.recoveryKitSaved = false
            recoveryKitImported = false
            presentError(SetupActionError.vaultPasswordMismatch)
            return false
        } catch {
            presentError(error)
            return false
        }
    }

    /// 오류 배너를 닫습니다.
    public func dismissError() {
        errorMessage = nil
    }

    /// 액션 오류를 한국어 메시지로 바꿔 화면에 표시합니다.
    func presentError(_ error: Error) {
        if let localized = error as? LocalizedError, let message = localized.errorDescription {
            errorMessage = message
        } else {
            errorMessage = "문제가 생겼어요. 잠시 후 다시 시도해 주세요."
        }
    }

    /// MEGA 단계에 머물러 있으면 완료 단계로 넘깁니다.
    /// 검증에 걸려 머물면 검증 메시지를 보여줍니다.
    func finishMegaStepIfNeeded() {
        guard state.step == .megaOptional else { return }
        if state.advance() {
            showsValidationMessage = false
        } else {
            showsValidationMessage = true
        }
    }

    /// 복구키트 모드에서 넘어갈 때 비밀번호를 항상 복구키트 값으로 맞춥니다.
    ///
    /// 다른 방식에서 만들거나 입력한 비밀번호가 남아 있으면 예전에는 그
    /// 값이 그대로 저장돼, 보관함 이름을 하나도 풀지 못하고 빈 목록이
    /// 됐습니다(#12, 추정 원인 중 하나). 붙여넣은 복구키트를 기준으로 합니다.
    private func fillPasswordsFromRecoveryKitIfNeeded() {
        guard state.step == .vaultChoice, state.mode == .recoveryKit,
              let kit = try? RecoveryKit.parse(state.recoveryKitText)
        else { return }
        state.password = kit.password
        state.password2 = kit.password2
        recoveryKitImported = true
    }

    /// 복구키트 가져오기 성공을 기록합니다.
    func markRecoveryKitImported() {
        recoveryKitImported = true
    }
}

// MARK: - 화면 바인딩용 패스스루

@MainActor
public extension SetupViewModel {
    var clientID: String {
        get { state.clientID }
        set { state.clientID = newValue }
    }

    var password: String {
        get { state.password }
        set { state.password = newValue }
    }

    var password2: String {
        get { state.password2 }
        set { state.password2 = newValue }
    }

    var recoveryKitText: String {
        get { state.recoveryKitText }
        set { state.recoveryKitText = newValue }
    }

    var megaEmail: String {
        get { state.megaEmail }
        set { state.megaEmail = newValue }
    }

    var megaTwoFactorCode: String {
        get { state.megaTwoFactorCode }
        set { state.megaTwoFactorCode = newValue }
    }

    var wantsMega: Bool {
        get { state.wantsMega }
        set { state.wantsMega = newValue }
    }

    /// 복구키트 저장 확인 체크입니다. 켜면 상태 머신에 저장 완료를 기록합니다.
    var recoveryKitSaved: Bool {
        get { state.recoveryKitSaved }
        set {
            if newValue {
                state.markRecoveryKitSaved()
            } else {
                state.recoveryKitSaved = false
            }
        }
    }
}

// MARK: - 화면 표시용 파생 값

@MainActor
public extension SetupViewModel {
    /// 진행 표시줄에 쓸 4단계 목록입니다.
    static var progressSteps: [SetupStep] {
        [.googleLogin, .vaultChoice, .recoveryKitSave, .megaOptional]
    }

    /// 현재 단계 번호(1~4)입니다. 완료 단계도 4로 표시합니다.
    var currentStepNumber: Int {
        switch state.step {
        case .googleLogin:
            1
        case .vaultChoice:
            2
        case .recoveryKitSave:
            3
        case .megaOptional, .completed:
            4
        }
    }

    var isCompleted: Bool {
        state.step == .completed
    }

    var canGoBack: Bool {
        state.step != .googleLogin && state.step != .completed
    }

    var canProceed: Bool {
        state.canProceed
    }

    var validationMessage: String? {
        state.validationMessage
    }

    /// 화면에 실제로 보여줄 검증 메시지입니다. 다음을 눌러 막힌 뒤에만 나옵니다.
    var visibleValidationMessage: String? {
        showsValidationMessage ? state.validationMessage : nil
    }

    var maskedClientID: String {
        state.maskedClientID
    }

    var isDriveConnected: Bool {
        state.isDriveConnected
    }

    var isLoginInProgress: Bool {
        state.isLoginInProgress
    }

    /// Client ID가 비어 있지 않고 로그인 중이 아닐 때만 시작할 수 있습니다.
    var canStartLogin: Bool {
        !state.isLoginInProgress
            && !state.clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 다음 버튼 제목입니다. 마지막 단계에서는 완료로 바뀝니다.
    var nextButtonTitle: String {
        state.step == .megaOptional ? "설정 완료" : "다음"
    }

    /// 만료 배지에 쓸 제목입니다. 만료 정보가 없으면 배지를 숨깁니다.
    var driveLoginExpiryBadgeTitle: String? {
        switch driveLoginExpiry {
        case .none:
            return nil
        case let .expires(at):
            let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "ko_KR"))
            return "\(driveLoginExpiry.koreanTitle) · \(at.formatted(style))"
        case .expired, .unknown:
            return driveLoginExpiry.koreanTitle
        }
    }

    /// 만료가 임박했거나 이미 만료돼 경고 색으로 보여줘야 하는지 여부입니다.
    var shouldWarnDriveLoginExpiry: Bool {
        driveLoginExpiry.shouldWarn(now: Date())
    }

    /// 저장·공유할 복구키트 텍스트입니다. 비밀번호가 평문으로 들어 있어
    /// 화면에 그대로 렌더링하지 않고 공유·저장 액션에만 넘깁니다.
    var recoveryKitExportText: String {
        if state.mode == .recoveryKit, !state.recoveryKitText.isEmpty {
            return state.recoveryKitText
        }
        return RecoveryKit(password: state.password, password2: state.password2).text()
    }
}
