import Foundation
import Security
import VaultCore

/// 로그인, 복구키트 가져오기·저장, MEGA 연결, 비밀번호 자동 생성을 맡습니다.
/// 실제 작업은 주입받은 `SetupActions` 클로저가 수행하고, 여기서는 상태 머신
/// 전이와 한국어 오류 표시만 책임집니다.
@MainActor
public extension SetupViewModel {
    /// Google 로그인을 시작합니다. 진행 중 취소할 수 있고, 취소해도
    /// 이미 연결된 Drive 상태는 유지됩니다.
    @discardableResult
    func startLogin() -> Task<Void, Never> {
        if let loginTask {
            return loginTask
        }
        dismissError()
        let clientID = state.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        state.beginLogin()
        loginGeneration += 1
        let generation = loginGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performLogin(clientID: clientID, generation: generation)
        }
        loginTask = task
        return task
    }

    /// 진행 중인 로그인을 취소합니다. 연결 상태는 그대로 둡니다.
    func cancelLogin() {
        loginGeneration += 1
        loginTask?.cancel()
        loginTask = nil
        actions.cancelLogin()
        state.cancelLogin()
    }

    private func performLogin(clientID: String, generation: Int) async {
        do {
            try await actions.login(clientID)
            guard generation == loginGeneration, !Task.isCancelled else { return }
            loginTask = nil
            state.completeLogin(clientID: clientID)
        } catch is CancellationError {
            guard generation == loginGeneration else { return }
            loginTask = nil
            state.cancelLogin()
        } catch {
            guard generation == loginGeneration else { return }
            loginTask = nil
            state.cancelLogin()
            presentError(error)
        }
    }

    /// 붙여넣은 복구키트 텍스트를 해석해 비밀번호를 채웁니다.
    func importRecoveryKit() async {
        dismissError()
        do {
            let kit = try await actions.importRecoveryKit(state.recoveryKitText)
            state.password = kit.password
            state.password2 = kit.password2
            markRecoveryKitImported()
        } catch {
            presentError(error)
        }
    }

    /// 복구키트를 저장 액션으로 넘기고, 성공하면 저장 완료로 기록합니다.
    /// Google Drive에는 올리지 않습니다.
    func saveRecoveryKit() async {
        dismissError()
        do {
            try await actions.saveRecoveryKit(recoveryKitExportText)
            state.markRecoveryKitSaved()
        } catch {
            presentError(error)
        }
    }

    /// MEGA 계정을 연결하고 성공하면 설정을 마칩니다.
    func connectMega() async {
        dismissError()
        do {
            try await actions.connectMega(state.megaEmail, state.megaTwoFactorCode)
            state.completeMega()
            finishMegaStepIfNeeded()
        } catch {
            presentError(error)
        }
    }

    /// 비밀번호와 보조 비밀번호를 32바이트 난수 base64url로 자동 생성합니다.
    /// 생성된 값은 화면에 평문으로 보여주지 않고 복구키트로만 저장합니다.
    func generatePasswords() {
        dismissError()
        do {
            state.password = try Self.makeBase64URLPassword(byteCount: 32)
            state.password2 = try Self.makeBase64URLPassword(byteCount: 32)
        } catch {
            presentError(error)
        }
    }

    /// `SecRandomCopyBytes` 난수를 패딩 없는 base64url 문자열로 만듭니다.
    internal static func makeBase64URLPassword(byteCount: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard status == errSecSuccess else {
            throw SetupActionError.passwordGenerationFailed
        }
        return SetupPasswordGenerator.base64URL(bytes: bytes)
    }
}
