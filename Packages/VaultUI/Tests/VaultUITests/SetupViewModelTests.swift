import VaultCore
import VaultUI
import XCTest

@MainActor
final class SetupViewModelTests: XCTestCase {
    private let dummyClientID = "1234567890-abcdefghijklmnopqrstuvwxyz012345.apps.googleusercontent.com"

    func testAdvanceWithoutLoginShowsValidationMessage() {
        let viewModel = SetupViewModel(actions: .mock)
        XCTAssertTrue(viewModel.state.step == .googleLogin)
        viewModel.advance()
        XCTAssertTrue(viewModel.state.step == .googleLogin)
        XCTAssertTrue(viewModel.showsValidationMessage)
        XCTAssertNotNil(viewModel.validationMessage)
        XCTAssertNotNil(viewModel.visibleValidationMessage)
    }

    func testMockLoginThenAdvanceToVaultChoice() async {
        let viewModel = SetupViewModel(actions: .mock)
        viewModel.clientID = dummyClientID
        await viewModel.startLogin().value
        XCTAssertTrue(viewModel.isDriveConnected)
        XCTAssertFalse(viewModel.isLoginInProgress)
        XCTAssertNil(viewModel.errorMessage)
        viewModel.advance()
        XCTAssertTrue(viewModel.state.step == .vaultChoice)
    }

    func testUnconnectedLoginShowsKoreanError() async {
        let viewModel = SetupViewModel()
        viewModel.clientID = dummyClientID
        await viewModel.startLogin().value
        XCTAssertFalse(viewModel.isDriveConnected)
        XCTAssertFalse(viewModel.isLoginInProgress)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertTrue(viewModel.errorMessage?.contains("Google") ?? false)
    }

    func testCancelLoginKeepsStepAndShowsNoError() async {
        let actions = SetupActions(login: { _ in
            try await Task.sleep(for: .seconds(60))
        })
        let viewModel = SetupViewModel(actions: actions)
        viewModel.clientID = dummyClientID
        let task = viewModel.startLogin()
        XCTAssertTrue(viewModel.isLoginInProgress)
        viewModel.cancelLogin()
        await task.value
        XCTAssertFalse(viewModel.isLoginInProgress)
        XCTAssertFalse(viewModel.isDriveConnected)
        XCTAssertTrue(viewModel.state.step == .googleLogin)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testCancelReloginPreservesExistingConnection() async {
        let gate = LoginGate()
        let actions = SetupActions(login: { _ in
            if await gate.nextCall() > 1 {
                try await Task.sleep(for: .seconds(60))
            }
        })
        let viewModel = SetupViewModel(actions: actions)
        viewModel.clientID = dummyClientID
        await viewModel.startLogin().value
        XCTAssertTrue(viewModel.isDriveConnected)
        let task = viewModel.startLogin()
        viewModel.cancelLogin()
        await task.value
        XCTAssertTrue(viewModel.isDriveConnected)
        XCTAssertFalse(viewModel.isLoginInProgress)
    }

    func testFullFlowWithGeneratedPasswordsAndSkipMega() async {
        let viewModel = await makeViewModelAtVaultChoice()
        viewModel.selectMode(.newVault)
        viewModel.generatePasswords()
        XCTAssertGreaterThanOrEqual(viewModel.password.count, 12)
        XCTAssertGreaterThanOrEqual(viewModel.password2.count, 12)
        viewModel.advance()
        XCTAssertTrue(viewModel.state.step == .recoveryKitSave)
        await viewModel.saveRecoveryKit()
        XCTAssertTrue(viewModel.recoveryKitSaved)
        viewModel.advance()
        XCTAssertTrue(viewModel.state.step == .megaOptional)
        viewModel.skipMega()
        XCTAssertTrue(viewModel.state.step == .completed)
        XCTAssertTrue(viewModel.isCompleted)
    }

    func testShortPasswordsBlockAdvance() async {
        let viewModel = await makeViewModelAtVaultChoice()
        viewModel.selectMode(.existingVault)
        viewModel.password = "short"
        viewModel.password2 = "short"
        viewModel.advance()
        XCTAssertTrue(viewModel.state.step == .vaultChoice)
        XCTAssertNotNil(viewModel.visibleValidationMessage)
    }

    func testGoBackPreservesInputsAndConnection() async {
        let viewModel = await makeViewModelAtVaultChoice()
        viewModel.selectMode(.existingVault)
        viewModel.password = "test-password-1234"
        viewModel.goBack()
        XCTAssertTrue(viewModel.state.step == .googleLogin)
        XCTAssertEqual(viewModel.clientID, dummyClientID)
        XCTAssertTrue(viewModel.isDriveConnected)
        viewModel.advance()
        XCTAssertTrue(viewModel.state.step == .vaultChoice)
        XCTAssertEqual(viewModel.password, "test-password-1234")
    }

    func testImportRecoveryKitFillsPasswords() async {
        let viewModel = SetupViewModel(actions: .mock)
        viewModel.selectMode(.recoveryKit)
        viewModel.recoveryKitText = Self.dummyRecoveryKitText
        await viewModel.importRecoveryKit()
        XCTAssertEqual(viewModel.password, "test-password-1234")
        XCTAssertEqual(viewModel.password2, "test-salt-123456")
        XCTAssertTrue(viewModel.recoveryKitImported)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testAdvanceFromRecoveryKitModeFillsPasswords() async {
        let viewModel = await makeViewModelAtVaultChoice()
        viewModel.selectMode(.recoveryKit)
        viewModel.recoveryKitText = Self.dummyRecoveryKitText
        viewModel.advance()
        XCTAssertTrue(viewModel.state.step == .recoveryKitSave)
        XCTAssertEqual(viewModel.password, "test-password-1234")
        XCTAssertEqual(viewModel.password2, "test-salt-123456")
    }

    func testAdvanceFromRecoveryKitModeReplacesLeftoverPasswords() async {
        let viewModel = await makeViewModelAtVaultChoice()
        viewModel.password = "leftover-password-from-new-vault"
        viewModel.password2 = "leftover-salt-from-new-vault"
        viewModel.selectMode(.recoveryKit)
        viewModel.recoveryKitText = Self.dummyRecoveryKitText
        viewModel.advance()
        XCTAssertTrue(viewModel.state.step == .recoveryKitSave)
        XCTAssertEqual(viewModel.password, "test-password-1234")
        XCTAssertEqual(viewModel.password2, "test-salt-123456")
    }

    func testImportInvalidRecoveryKitShowsError() async {
        let viewModel = SetupViewModel(actions: .mock)
        viewModel.selectMode(.recoveryKit)
        viewModel.recoveryKitText = "복구키트가 아닌 텍스트"
        await viewModel.importRecoveryKit()
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.recoveryKitImported)
    }

    func testRecoveryKitExportTextUsesEnteredPasswords() {
        let viewModel = SetupViewModel(actions: .mock)
        viewModel.password = "test-password-1234"
        viewModel.password2 = "test-salt-123456"
        XCTAssertTrue(viewModel.recoveryKitExportText.contains("CloudVault 복구 키트"))
        XCTAssertTrue(viewModel.recoveryKitExportText.contains("test-password-1234"))
    }

    func testConnectMegaCompletesSetup() async {
        let viewModel = await makeViewModelAtMegaStep()
        viewModel.wantsMega = true
        viewModel.megaEmail = "name@example.com"
        viewModel.megaTwoFactorCode = "123456"
        await viewModel.connectMega()
        XCTAssertTrue(viewModel.state.step == .completed)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testGeneratedPasswordsAreBase64URL() {
        let viewModel = SetupViewModel(actions: .mock)
        viewModel.generatePasswords()
        XCTAssertEqual(viewModel.password.count, 43)
        XCTAssertEqual(viewModel.password2.count, 43)
        XCTAssertNotEqual(viewModel.password, viewModel.password2)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        XCTAssertTrue(viewModel.password.unicodeScalars.allSatisfy { allowed.contains($0) })
        XCTAssertTrue(viewModel.password2.unicodeScalars.allSatisfy { allowed.contains($0) })
    }

    func testMaskedClientIDHidesOriginal() {
        let viewModel = SetupViewModel(actions: .mock)
        viewModel.clientID = dummyClientID
        XCTAssertFalse(viewModel.maskedClientID.isEmpty)
        XCTAssertNotEqual(viewModel.maskedClientID, dummyClientID)
    }

    func testDriveLoginExpiryBadge() {
        let expired = SetupViewModel(actions: .mock, driveLoginExpiry: .expired)
        XCTAssertNotNil(expired.driveLoginExpiryBadgeTitle)
        XCTAssertTrue(expired.shouldWarnDriveLoginExpiry)
        let none = SetupViewModel(actions: .mock, driveLoginExpiry: .none)
        XCTAssertNil(none.driveLoginExpiryBadgeTitle)
        XCTAssertFalse(none.shouldWarnDriveLoginExpiry)
        let unknown = SetupViewModel(actions: .mock, driveLoginExpiry: .unknown)
        XCTAssertNotNil(unknown.driveLoginExpiryBadgeTitle)
    }

    func testPreviewViewModelUsesMockActions() async {
        let viewModel = SetupViewModel.preview
        XCTAssertTrue(viewModel.state.step == .googleLogin)
        XCTAssertFalse(viewModel.clientID.isEmpty)
        await viewModel.startLogin().value
        XCTAssertTrue(viewModel.isDriveConnected)
    }

    // MARK: - 도우미

    private func makeViewModelAtVaultChoice() async -> SetupViewModel {
        let viewModel = SetupViewModel(actions: .mock)
        viewModel.clientID = dummyClientID
        await viewModel.startLogin().value
        viewModel.advance()
        return viewModel
    }

    private func makeViewModelAtMegaStep() async -> SetupViewModel {
        let viewModel = await makeViewModelAtVaultChoice()
        viewModel.selectMode(.newVault)
        viewModel.generatePasswords()
        viewModel.advance()
        await viewModel.saveRecoveryKit()
        viewModel.advance()
        return viewModel
    }

    private static let dummyRecoveryKitText = """
    CloudVault 복구 키트

    비밀번호(password)      : test-password-1234
    보조 비밀번호(password2) : test-salt-123456
    저장 위치            : Google Drive 의 "gdrive:vault"
    파일명 암호화        : standard
    폴더명 암호화        : true
    파일명 인코딩        : base32
    """
}

/// 첫 로그인은 성공하고 두 번째부터는 매달리는 목 로그인용 게이트입니다.
private actor LoginGate {
    private var calls = 0

    func nextCall() -> Int {
        calls += 1
        return calls
    }
}
