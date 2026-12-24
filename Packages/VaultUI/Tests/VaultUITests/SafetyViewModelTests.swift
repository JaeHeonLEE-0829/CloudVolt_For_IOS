import Foundation
import VaultCore
import VaultUI
import XCTest

@MainActor
final class SafetyViewModelTests: XCTestCase {
    func testMockLoadShowsSnapshotsAndSubscriptionAlert() async {
        let viewModel = SafetyViewModel()
        await viewModel.load()

        XCTAssertEqual(viewModel.snapshots.count, 3)
        XCTAssertEqual(viewModel.snapshots.first?.reason, .daily)
        XCTAssertEqual(viewModel.subscriptionStatus.alert, .endingSoon(daysLeft: 5))
        XCTAssertGreaterThan(viewModel.subscriptionStatus.usageFraction, 0)
        XCTAssertLessThan(viewModel.subscriptionStatus.usageFraction, 1)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.isLoading)
    }

    func testCreateSnapshotPrependsManualSnapshot() async {
        let viewModel = SafetyViewModel()
        await viewModel.load()
        await viewModel.createSnapshot()

        XCTAssertEqual(viewModel.snapshots.count, 4)
        XCTAssertEqual(viewModel.snapshots.first?.reason, .manual)
        XCTAssertEqual(viewModel.statusMessage, "백업 스냅샷을 만들었어요.")
    }

    func testRestoreSnapshotUpdatesSettingsAndKeepsThemOnFailure() async throws {
        var actions = SafetyActions.mock
        actions.restoreSnapshot = { _ in SafetySettings(theme: .dark) }
        let viewModel = SafetyViewModel(actions: actions)
        let snapshot = try XCTUnwrap(SafetyMockData.snapshots.first)
        await viewModel.restoreSnapshot(snapshot)
        XCTAssertEqual(viewModel.settings.theme, .dark)
        XCTAssertEqual(viewModel.snapshots.count, 3)
        XCTAssertNil(viewModel.errorMessage)

        actions.restoreSnapshot = { throw SafetyBackupError.corruptedSnapshot($0) }
        let failing = SafetyViewModel(actions: actions, settings: SafetySettings(theme: .light))
        await failing.restoreSnapshot(snapshot)
        XCTAssertEqual(failing.settings.theme, .light)
        XCTAssertEqual(failing.errorMessage, "백업이 손상되어 복원할 수 없습니다.")
        XCTAssertNil(failing.statusMessage)
    }

    func testSettingsAndBrowserStateSurviveBackup() async throws {
        let settings = SafetySettings(
            isBiometricLockEnabled: true,
            autoLockInterval: .fiveMinutes,
            theme: .dark,
            fontSize: .large,
            noteAutoHideSeconds: 20,
            receivesTestReleases: true
        )
        XCTAssertEqual(try SafetySettings(backupData: settings.backupData()), settings)
        // 1.0.31까지의 스냅샷에는 받을 버전이 없습니다.
        let old = #"{"biometricLockEnabled":false,"autoLockIntervalSeconds":0,"theme":"dark","fontSize":"large","noteAutoHideSeconds":20}"#
        XCTAssertFalse(try SafetySettings(backupData: Data(old.utf8)).receivesTestReleases)
        XCTAssertThrowsError(try SafetySettings(backupData: Data(#"{"theme":"dark"}"#.utf8)))

        let browser = BrowserViewModel()
        let item = try XCTUnwrap(browser.currentItems.first)
        browser.toggleFavorite(item)
        browser.preferences.viewMode = .iconsMedium
        let data = try JSONEncoder().encode(browser.stateBackup)
        browser.toggleFavorite(item)
        browser.preferences.viewMode = .list
        try await browser.restore(JSONDecoder().decode(BrowserStateBackup.self, from: data))
        XCTAssertTrue(browser.isFavorite(item))
        XCTAssertEqual(browser.preferences.viewMode, .iconsMedium)
    }

    func testInstallReleaseTellsWhyItDidNotStart() async throws {
        let address = "https://github.com/JaeHeonLEE-0829/CloudVolt_For_IOS/releases/download/v1.0.31/a.ipa"
        let json = #"[{"tag_name":"v1.0.31","draft":false,"prerelease":false,"#
            + #""assets":[{"name":"a.ipa","size":1,"browser_download_url":"\#(address)"}]}]"#
        let releases = try XCTUnwrap(AppRelease.parseGitHubReleases(Data(json.utf8), includesTestReleases: false))
        var actions = SafetyActions.mock
        actions.loadReleases = { releases }
        actions.installRelease = { _ in throw SafetyBackupError.corruptedSnapshot("x") }
        let failing = SafetyViewModel(actions: actions)
        await failing.loadReleases()
        XCTAssertEqual(failing.releases, releases)
        await failing.installRelease(releases[0])
        XCTAssertEqual(failing.releaseInstallMessage?.hasPrefix("지금 상태를 백업하지 못해서"), true)
        XCTAssertFalse(failing.isInstallingRelease)

        actions.installRelease = { _ in false }
        let withoutSideStore = SafetyViewModel(actions: actions)
        await withoutSideStore.installRelease(releases[0])
        XCTAssertEqual(withoutSideStore.releaseInstallMessage?.contains("릴리스 페이지"), true)

        await withoutSideStore.loadReleases()
        await withoutSideStore.setReceivesTestReleases(true)
        XCTAssertTrue(withoutSideStore.settings.receivesTestReleases)
        XCTAssertTrue(withoutSideStore.releases.isEmpty)
    }

    func testDiagnosticReportPreviewAndShare() async {
        let shared = SharedTextBox()
        var actions = SafetyActions.mock
        actions.shareDiagnosticReport = { text in
            await shared.set(text)
        }
        let viewModel = SafetyViewModel(actions: actions)

        await viewModel.shareDiagnosticReport()
        XCTAssertEqual(viewModel.errorMessage, "먼저 진단 리포트를 만들어 주세요.")
        viewModel.dismissError()

        await viewModel.loadDiagnosticReport()
        XCTAssertNotNil(viewModel.diagnosticReportText)
        XCTAssertTrue(viewModel.diagnosticReportText?.contains("마스킹") == true)

        await viewModel.shareDiagnosticReport()
        let sharedText = await shared.value
        XCTAssertEqual(sharedText, viewModel.diagnosticReportText)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testDecryptedBackupPlanAndStart() async {
        let viewModel = SafetyViewModel()
        XCTAssertNil(viewModel.decryptedBackupPlan)

        await viewModel.loadDecryptedBackupPlan()
        XCTAssertEqual(viewModel.decryptedBackupPlan?.itemCount, 1_248)
        XCTAssertGreaterThan(viewModel.decryptedBackupPlan?.totalBytes ?? 0, 0)

        await viewModel.startDecryptedBackup()
        XCTAssertEqual(viewModel.statusMessage, "전체 복호화 백업을 마쳤어요.")
    }

    func testFailedBackupIsNotReportedAsSuccess() async {
        var actions = SafetyActions.mock
        actions.runDecryptedBackup = { _, _ in
            SafetyDecryptedBackupResult(writtenFileCount: 3, failureCount: 2)
        }
        let viewModel = SafetyViewModel(actions: actions)
        await viewModel.startDecryptedBackup()
        XCTAssertNil(viewModel.statusMessage)
        XCTAssertEqual(viewModel.errorMessage, "파일 2개를 백업하지 못했어요. 다시 시작해 주세요.")

        // 계획을 못 불러온 것을 "항목이 없다"고 하지 않습니다.
        actions.loadDecryptedBackupPlan = { throw CancellationError() }
        let offline = SafetyViewModel(actions: actions)
        await offline.startDecryptedBackup()
        XCTAssertEqual(offline.errorMessage, "복호화 백업 계획을 불러오지 못했어요.")
    }

    func testStartDecryptedBackupWithEmptyPlanShowsError() async {
        var actions = SafetyActions.mock
        actions.loadDecryptedBackupPlan = { SafetyDecryptedBackupPlan() }
        let viewModel = SafetyViewModel(actions: actions)

        await viewModel.startDecryptedBackup()
        XCTAssertEqual(viewModel.errorMessage, "백업할 항목이 없어요.")
    }

    func testSettingsChangesAreSaved() async {
        let saved = SavedSettingsBox()
        var actions = SafetyActions.mock
        actions.saveSettings = { settings in
            await saved.append(settings)
        }
        let viewModel = SafetyViewModel(actions: actions)

        await viewModel.setBiometricLockEnabled(true)
        await viewModel.setAutoLockInterval(.fiveMinutes)
        await viewModel.setTheme(.dark)
        await viewModel.setFontSize(.large)
        await viewModel.setNoteAutoHideSeconds(20)

        XCTAssertTrue(viewModel.settings.isBiometricLockEnabled)
        XCTAssertEqual(viewModel.settings.autoLockInterval, .fiveMinutes)
        XCTAssertEqual(viewModel.settings.theme, .dark)
        XCTAssertEqual(viewModel.settings.fontSize, .large)
        XCTAssertEqual(viewModel.settings.noteAutoHideSeconds, 20)
        let savedSettings = await saved.values
        XCTAssertEqual(savedSettings.count, 5)
        XCTAssertEqual(savedSettings.last, viewModel.settings)
    }

    func testInvalidNoteAutoHideKeepsPreviousValue() async {
        let viewModel = SafetyViewModel(
            settings: SafetySettings(noteAutoHideSeconds: 30)
        )
        await viewModel.setNoteAutoHideSeconds(7)
        XCTAssertEqual(viewModel.settings.noteAutoHideSeconds, 30)
    }

    func testSettingsSaveFailureRollsBack() async {
        var actions = SafetyActions.mock
        actions.saveSettings = { _ in
            throw SafetyTestError(message: "설정을 저장하지 못했어요. 다시 시도해 주세요.")
        }
        let viewModel = SafetyViewModel(actions: actions)

        await viewModel.setBiometricLockEnabled(true)
        XCTAssertFalse(viewModel.settings.isBiometricLockEnabled)
        XCTAssertEqual(
            viewModel.errorMessage,
            "설정을 저장하지 못했어요. 다시 시도해 주세요."
        )
    }

    func testLoadFailureShowsKoreanFallback() async {
        var actions = SafetyActions.mock
        actions.loadSnapshots = {
            throw SafetyTestError(message: "internal failure 0x2A")
        }
        let viewModel = SafetyViewModel(actions: actions)

        await viewModel.load()
        XCTAssertEqual(viewModel.errorMessage, "안전장치 정보를 불러오지 못했어요.")
        XCTAssertTrue(viewModel.snapshots.isEmpty)
    }

    func testLogoutHiddenWithoutActionAndRunsWhenConnected() async {
        let mockViewModel = SafetyViewModel()
        XCTAssertFalse(mockViewModel.canLogout)
        await mockViewModel.logout()
        XCTAssertNil(mockViewModel.errorMessage)

        let box = LogoutCallBox()
        var actions = SafetyActions.mock
        actions.logout = {
            await box.record()
        }
        let viewModel = SafetyViewModel(actions: actions)
        XCTAssertTrue(viewModel.canLogout)
        await viewModel.logout()
        let calls = await box.calls
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(viewModel.isLoggingOut)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testLogoutFailureShowsKoreanError() async {
        var actions = SafetyActions.mock
        actions.logout = {
            throw SafetyTestError(message: "internal failure 0x2A")
        }
        let viewModel = SafetyViewModel(actions: actions)

        await viewModel.logout()
        XCTAssertEqual(
            viewModel.errorMessage,
            "로그아웃하지 못했어요. 잠시 후 다시 시도해 주세요."
        )
        XCTAssertFalse(viewModel.isLoggingOut)
    }

    func testKoreanTitles() {
        XCTAssertEqual(BackupReason.daily.safetyKoreanTitle, "일일 백업")
        XCTAssertEqual(BackupReason.beforeRestore.safetyKoreanTitle, "복원 전 백업")
        XCTAssertEqual(AutoLockInterval.immediate.safetyKoreanTitle, "즉시")
        XCTAssertEqual(AutoLockInterval.fifteenMinutes.safetyKoreanTitle, "15분 뒤")
        XCTAssertEqual(SubscriptionAlert.overQuota.safetyKoreanTitle, "저장 용량을 초과했어요")
        XCTAssertEqual(SafetyTheme.system.koreanTitle, "시스템")
        XCTAssertEqual(SafetyFontSize.large.koreanTitle, "크게")
    }
}

private struct SafetyTestError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

private actor SharedTextBox {
    private(set) var value: String?
    func set(_ text: String) {
        value = text
    }
}

private actor SavedSettingsBox {
    private(set) var values: [SafetySettings] = []
    func append(_ settings: SafetySettings) {
        values.append(settings)
    }
}

private actor LogoutCallBox {
    private(set) var calls = 0

    func record() {
        calls += 1
    }
}
