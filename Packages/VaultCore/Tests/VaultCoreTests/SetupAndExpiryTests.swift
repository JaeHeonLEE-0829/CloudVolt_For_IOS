import Foundation
import VaultCore
import XCTest

final class DriveLoginExpiryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let evaluator = DriveLoginExpiryEvaluator()

    func testNoTokenIsNone() {
        let state = evaluator.evaluate(
            hasRefreshToken: false,
            refreshTokenExpiresAt: nil,
            accessTokenExpiresAt: nil,
            invalidGrant: false,
            now: now
        )
        XCTAssertEqual(state, .none)
        XCTAssertFalse(state.shouldWarn(now: now))
        XCTAssertNil(state.daysRemaining(now: now))
    }

    func testInvalidGrantIsExpired() {
        let state = evaluator.evaluate(
            hasRefreshToken: true,
            refreshTokenExpiresAt: now.addingTimeInterval(86_400),
            accessTokenExpiresAt: nil,
            invalidGrant: true,
            now: now
        )
        XCTAssertEqual(state, .expired)
        XCTAssertTrue(state.shouldWarn(now: now))
    }

    func testRefreshTokenExpiry() {
        let future = now.addingTimeInterval(3 * 86_400)
        XCTAssertEqual(
            evaluator.evaluate(
                hasRefreshToken: true,
                refreshTokenExpiresAt: future,
                accessTokenExpiresAt: nil,
                invalidGrant: false,
                now: now
            ),
            .expires(at: future)
        )
        XCTAssertEqual(
            evaluator.evaluate(
                hasRefreshToken: true,
                refreshTokenExpiresAt: now.addingTimeInterval(-1),
                accessTokenExpiresAt: nil,
                invalidGrant: false,
                now: now
            ),
            .expired
        )
        XCTAssertEqual(
            evaluator.evaluate(
                hasRefreshToken: true,
                refreshTokenExpiresAt: nil,
                accessTokenExpiresAt: future,
                invalidGrant: false,
                now: now
            ),
            .unknown
        )
    }

    func testAccessTokenOnlyExpiry() {
        let future = now.addingTimeInterval(3_600)
        XCTAssertEqual(
            evaluator.evaluate(
                hasRefreshToken: false,
                refreshTokenExpiresAt: nil,
                accessTokenExpiresAt: future,
                invalidGrant: false,
                now: now
            ),
            .expires(at: future)
        )
        XCTAssertEqual(
            evaluator.evaluate(
                hasRefreshToken: false,
                refreshTokenExpiresAt: nil,
                accessTokenExpiresAt: now.addingTimeInterval(-3_600),
                invalidGrant: false,
                now: now
            ),
            .expired
        )
    }

    func testShouldWarnWithinSevenDaysAndDaysRemaining() {
        let inSevenDays = DriveLoginExpiryState.expires(at: now.addingTimeInterval(7 * 86_400))
        XCTAssertTrue(inSevenDays.shouldWarn(now: now))
        XCTAssertEqual(inSevenDays.daysRemaining(now: now), 7)

        let inEightDays = DriveLoginExpiryState.expires(at: now.addingTimeInterval(8 * 86_400))
        XCTAssertFalse(inEightDays.shouldWarn(now: now))
        XCTAssertEqual(inEightDays.daysRemaining(now: now), 8)

        let inHalfDay = DriveLoginExpiryState.expires(at: now.addingTimeInterval(43_200))
        XCTAssertTrue(inHalfDay.shouldWarn(now: now))
        XCTAssertEqual(inHalfDay.daysRemaining(now: now), 0)

        XCTAssertFalse(DriveLoginExpiryState.unknown.shouldWarn(now: now))
        XCTAssertNil(DriveLoginExpiryState.expired.daysRemaining(now: now))
    }

    func testKoreanTitles() {
        XCTAssertFalse(DriveLoginExpiryState.none.koreanTitle.isEmpty)
        XCTAssertFalse(DriveLoginExpiryState.expires(at: now).koreanTitle.isEmpty)
        XCTAssertFalse(DriveLoginExpiryState.expired.koreanTitle.isEmpty)
        XCTAssertFalse(DriveLoginExpiryState.unknown.koreanTitle.isEmpty)
    }
}

final class SetupStateMachineTests: XCTestCase {
    private func loggedInMachine() -> SetupStateMachine {
        var machine = SetupStateMachine()
        machine.completeLogin(clientID: "1234567890abcdef.apps.googleusercontent.com")
        return machine
    }

    func testStepAndModeTitles() {
        XCTAssertEqual(SetupStep.allCases.count, 5)
        XCTAssertEqual(SetupStep.googleLogin.rawValue, 0)
        XCTAssertEqual(SetupStep.completed.rawValue, 4)
        for step in SetupStep.allCases {
            XCTAssertFalse(step.koreanTitle.isEmpty)
        }
        XCTAssertEqual(SetupVaultMode.allCases.count, 3)
        for mode in SetupVaultMode.allCases {
            XCTAssertFalse(mode.koreanTitle.isEmpty)
        }
    }

    func testLoginStepRequiresConnectionAndCancelPreserves() {
        var machine = SetupStateMachine()
        XCTAssertEqual(machine.step, .googleLogin)
        XCTAssertFalse(machine.canProceed)
        XCTAssertNotNil(machine.validationMessage)
        XCTAssertFalse(machine.advance())
        XCTAssertEqual(machine.step, .googleLogin)

        machine.beginLogin()
        XCTAssertTrue(machine.isLoginInProgress)
        XCTAssertFalse(machine.canProceed)
        machine.cancelLogin()
        XCTAssertFalse(machine.isLoginInProgress)
        XCTAssertFalse(machine.isDriveConnected)

        machine.completeLogin(clientID: "client-id-value")
        XCTAssertTrue(machine.isDriveConnected)
        XCTAssertTrue(machine.canProceed)

        // 재로그인을 취소해도 기존 연결과 Client ID가 보존됩니다.
        machine.beginLogin()
        machine.cancelLogin()
        XCTAssertTrue(machine.isDriveConnected)
        XCTAssertEqual(machine.clientID, "client-id-value")
        XCTAssertTrue(machine.advance())
        XCTAssertEqual(machine.step, .vaultChoice)
    }

    func testNewVaultPasswordValidation() {
        var machine = loggedInMachine()
        XCTAssertTrue(machine.advance())
        machine.selectMode(.newVault)
        machine.password = "short"
        machine.password2 = "also-short"
        XCTAssertFalse(machine.canProceed)
        machine.password = "long-enough-password"
        XCTAssertFalse(machine.canProceed)
        machine.password2 = "long-enough-password2"
        XCTAssertTrue(machine.canProceed)
        XCTAssertNil(machine.validationMessage)
    }

    func testExistingVaultPasswordValidation() {
        var machine = loggedInMachine()
        XCTAssertTrue(machine.advance())
        machine.selectMode(.existingVault)
        machine.password = "long-enough-password"
        machine.password2 = ""
        XCTAssertTrue(machine.canProceed)
        machine.password2 = "short"
        XCTAssertFalse(machine.canProceed)
        machine.password2 = "long-enough-password2"
        XCTAssertTrue(machine.canProceed)
        machine.password = "short"
        XCTAssertFalse(machine.canProceed)
    }

    func testRecoveryKitModeValidation() {
        var machine = loggedInMachine()
        XCTAssertTrue(machine.advance())
        machine.selectMode(.recoveryKit)
        XCTAssertFalse(machine.canProceed)
        machine.recoveryKitText = "형식이 아닌 텍스트"
        XCTAssertFalse(machine.canProceed)
        machine.recoveryKitText = """
        CloudVault 복구 키트

        비밀번호(password)      : dummy-password-1234
        보조 비밀번호(password2) : dummy-salt-123456
        저장 위치            : Google Drive 의 "gdrive:vault"
        파일명 암호화        : standard
        폴더명 암호화        : true
        파일명 인코딩        : base32
        """
        XCTAssertTrue(machine.canProceed)
    }

    func testFullFlowNewVaultSkipMega() {
        var machine = loggedInMachine()
        XCTAssertTrue(machine.advance())
        machine.password = "long-enough-password"
        machine.password2 = "long-enough-password2"
        XCTAssertTrue(machine.advance())
        XCTAssertEqual(machine.step, .recoveryKitSave)
        XCTAssertFalse(machine.canProceed)
        XCTAssertFalse(machine.advance())
        machine.markRecoveryKitSaved()
        XCTAssertTrue(machine.advance())
        XCTAssertEqual(machine.step, .megaOptional)
        XCTAssertTrue(machine.canProceed)
        machine.skipMega()
        XCTAssertEqual(machine.step, .completed)
        XCTAssertFalse(machine.advance())
    }

    func testMegaValidationAndComplete() {
        var machine = loggedInMachine()
        XCTAssertTrue(machine.advance())
        machine.password = "long-enough-password"
        machine.password2 = "long-enough-password2"
        XCTAssertTrue(machine.advance())
        machine.markRecoveryKitSaved()
        XCTAssertTrue(machine.advance())
        XCTAssertEqual(machine.step, .megaOptional)

        machine.wantsMega = true
        machine.megaEmail = "not-an-email"
        machine.megaTwoFactorCode = "123456"
        XCTAssertFalse(machine.canProceed)
        machine.megaEmail = "user@example.com"
        machine.megaTwoFactorCode = "  "
        XCTAssertFalse(machine.canProceed)
        machine.megaTwoFactorCode = "123456"
        XCTAssertTrue(machine.canProceed)
        machine.completeMega()
        XCTAssertEqual(machine.step, .completed)
    }

    func testGoBackPreservesInput() {
        var machine = loggedInMachine()
        XCTAssertTrue(machine.advance())
        machine.password = "long-enough-password"
        machine.goBack()
        XCTAssertEqual(machine.step, .googleLogin)
        XCTAssertEqual(machine.password, "long-enough-password")
        machine.goBack()
        XCTAssertEqual(machine.step, .googleLogin)
    }

    func testMaskClientID() {
        XCTAssertEqual(SetupStateMachine.maskClientID("1234567890abcdef"), "123456…cdef")
        XCTAssertEqual(SetupStateMachine.maskClientID("1234567890"), "••••••••••")
        XCTAssertEqual(SetupStateMachine.maskClientID("short"), "•••••")
        XCTAssertEqual(SetupStateMachine.maskClientID(""), "")

        var machine = SetupStateMachine()
        machine.completeLogin(clientID: "1234567890abcdef")
        XCTAssertEqual(machine.maskedClientID, "123456…cdef")
    }

    func testBase64URL() {
        XCTAssertEqual(SetupPasswordGenerator.base64URL(bytes: []), "")
        XCTAssertEqual(SetupPasswordGenerator.base64URL(bytes: [1]), "AQ")
        XCTAssertEqual(SetupPasswordGenerator.base64URL(bytes: [0xFB, 0xFF, 0xFE]), "-__-")
        XCTAssertEqual(SetupPasswordGenerator.base64URL(bytes: [UInt8]("hello".utf8)), "aGVsbG8")

        let generated = SetupPasswordGenerator.generate()
        XCTAssertEqual(generated.count, 43)
        XCTAssertFalse(generated.contains("+"))
        XCTAssertFalse(generated.contains("/"))
        XCTAssertFalse(generated.contains("="))
    }
}
