import VaultCore
import VaultUI
import XCTest

/// 설정 완료 시 보관함 비밀번호를 공유 Keychain에 저장하는 경계 테스트입니다.
@MainActor
final class SetupPersistPasswordsTests: XCTestCase {
    private let dummyClientID = "1234567890-abcdefghijklmnopqrstuvwxyz012345.apps.googleusercontent.com"

    func testPersistVaultPasswordsAfterCompletion() async {
        let saved = SavedPasswordsBox()
        var actions = SetupActions.mock
        actions.saveVaultPasswords = { password, password2 in
            await saved.record(password: password, password2: password2)
        }
        let viewModel = SetupViewModel(actions: actions)
        viewModel.clientID = dummyClientID
        await viewModel.startLogin().value
        viewModel.advance()
        viewModel.selectMode(.newVault)
        viewModel.generatePasswords()
        let expectedPassword = viewModel.password
        let expectedPassword2 = viewModel.password2
        viewModel.advance()
        await viewModel.saveRecoveryKit()
        viewModel.advance()

        // 완료 전에는 저장하지 않습니다.
        let savedBeforeCompletion = await viewModel.persistVaultPasswordsIfNeeded()
        XCTAssertFalse(savedBeforeCompletion)
        XCTAssertFalse(viewModel.vaultPasswordsSaved)

        viewModel.skipMega()
        XCTAssertTrue(viewModel.isCompleted)
        let savedAfterCompletion = await viewModel.persistVaultPasswordsIfNeeded()
        XCTAssertTrue(savedAfterCompletion)
        XCTAssertTrue(viewModel.vaultPasswordsSaved)
        XCTAssertNil(viewModel.errorMessage)
        let recorded = await saved.values
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.password, expectedPassword)
        XCTAssertEqual(recorded.first?.password2, expectedPassword2)

        // 두 번 호출해도 다시 저장하지 않습니다.
        _ = await viewModel.persistVaultPasswordsIfNeeded()
        let recordedAgain = await saved.values
        XCTAssertEqual(recordedAgain.count, 1)
    }

    func testPersistVaultPasswordsFailureShowsErrorAndCanRetry() async {
        let gate = SavePasswordsGate()
        var actions = SetupActions.mock
        actions.saveVaultPasswords = { _, _ in
            if await gate.nextCall() == 1 {
                throw SetupActionError.notConnected("저장 연결이 준비되지 않았어요.")
            }
        }
        let viewModel = SetupViewModel(actions: actions)
        viewModel.clientID = dummyClientID
        await viewModel.startLogin().value
        viewModel.advance()
        viewModel.selectMode(.newVault)
        viewModel.generatePasswords()
        viewModel.advance()
        await viewModel.saveRecoveryKit()
        viewModel.advance()
        viewModel.skipMega()

        let firstAttempt = await viewModel.persistVaultPasswordsIfNeeded()
        XCTAssertFalse(firstAttempt)
        XCTAssertFalse(viewModel.vaultPasswordsSaved)
        XCTAssertNotNil(viewModel.errorMessage)

        let secondAttempt = await viewModel.persistVaultPasswordsIfNeeded()
        XCTAssertTrue(secondAttempt)
        XCTAssertTrue(viewModel.vaultPasswordsSaved)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testPasswordMismatchReturnsToVaultChoice() async {
        var actions = SetupActions.mock
        actions.saveVaultPasswords = { _, _ in
            throw SetupActionError.vaultPasswordMismatch
        }
        let viewModel = SetupViewModel(actions: actions)
        viewModel.clientID = dummyClientID
        await viewModel.startLogin().value
        viewModel.advance()
        viewModel.selectMode(.newVault)
        viewModel.generatePasswords()
        viewModel.advance()
        await viewModel.saveRecoveryKit()
        viewModel.advance()
        viewModel.skipMega()

        let saved = await viewModel.persistVaultPasswordsIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertFalse(viewModel.vaultPasswordsSaved)
        XCTAssertTrue(viewModel.state.step == .vaultChoice)
        XCTAssertFalse(viewModel.recoveryKitSaved)
        XCTAssertNotNil(viewModel.errorMessage)
    }
}

/// 저장된 보관함 비밀번호를 기록하는 상자입니다(더미 값만 사용).
private actor SavedPasswordsBox {
    private(set) var values: [(password: String, password2: String)] = []

    func record(password: String, password2: String) {
        values.append((password, password2))
    }
}

/// 첫 저장만 실패시키는 게이트입니다.
private actor SavePasswordsGate {
    private var calls = 0

    func nextCall() -> Int {
        calls += 1
        return calls
    }
}
