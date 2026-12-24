import Foundation
import Observation
import UIKit
import VaultAppleAdapters
import VaultCore
import VaultUI

/// 안전장치 설정·앱 잠금·Share 큐 인계를 앱 루트에 연결합니다.
///
/// 설정 저장은 `UserDefaults`에, 잠금 판정은 코어
/// `AppLockStateMachine`에 맡깁니다. 백업 스냅샷·진단 리포트는 코어에,
/// 구독 상태·스누즈·전체 복호화 백업·로그아웃은
/// `AppServiceIntegration` 실연동에 연결합니다.
@MainActor
@Observable
final class AppSafetyIntegration {
    private(set) var settings: SafetySettings
    private(set) var lockErrorMessage: String?
    private(set) var isAuthenticating = false
    /// Share Extension이 적재해 둔 업로드 대기 항목 수입니다. 익스텐션이 직접 올리는 중인 것은 뺍니다.
    private(set) var pendingShareCount = 0
    private(set) var isUploadingShares = false

    @ObservationIgnored
    private var lockMachine: AppLockStateMachine
    @ObservationIgnored
    private let biometricAdapter = BiometricLockAdapter()
    @ObservationIgnored
    private var shareRecheckTask: Task<Void, Never>?
    @ObservationIgnored
    let defaults: UserDefaults
    @ObservationIgnored
    let services: AppServiceIntegration
    @ObservationIgnored
    let extensionIntegration: AppExtensionIntegration
    /// 안전 스냅샷에 즐겨찾기와 보기 설정을 함께 넣기 위한 탐색기입니다.
    @ObservationIgnored
    weak var browserViewModel: BrowserViewModel?

    enum DefaultsKey {
        static let biometricLockEnabled = "safety.biometricLockEnabled"
        static let autoLockInterval = "safety.autoLockInterval"
        static let theme = "safety.theme"
        static let fontSize = "safety.fontSize"
        static let noteAutoHideSeconds = "safety.noteAutoHideSeconds"
        static let receivesTestReleases = "update.receivesTestReleases"
        static let lastBackupBuild = "safety.lastBackupBuild"
        static let lastUpdateCheckAt = "update.lastCheckedAt"
        static let lastKnownReleaseTag = "update.lastKnownReleaseTag"
    }

    init(
        services: AppServiceIntegration,
        extensionIntegration: AppExtensionIntegration,
        defaults: UserDefaults = .standard
    ) {
        self.services = services
        self.extensionIntegration = extensionIntegration
        self.defaults = defaults
        let loaded = Self.loadSettings(from: defaults)
        settings = loaded
        // 잠금이 켜져 있으면 상태 머신이 시작 시점부터 잠긴 상태입니다.
        lockMachine = AppLockStateMachine(
            isEnabled: loaded.isBiometricLockEnabled,
            interval: loaded.autoLockInterval
        )
    }

    var isLocked: Bool {
        settings.isBiometricLockEnabled && lockMachine.isLocked
    }

    var biometryTitle: String {
        biometricAdapter.biometryKind.koreanTitle
    }

    /// 안전장치 화면 액션을 만듭니다.
    ///
    /// 스냅샷·진단·설정 저장은 이 객체가, 구독 상태·스누즈·전체
    /// 복호화 백업(문서 피커 목적지 선택 포함)·로그아웃은
    /// `AppServiceIntegration`이 실제로 수행합니다.
    func makeSafetyActions() -> SafetyActions {
        let services = services
        let extensionIntegration = extensionIntegration
        return SafetyActions(
            loadSnapshots: { [weak self] in try await self?.loadSnapshots() ?? [] },
            createSnapshot: { [weak self] in try await self?.createSnapshot() ?? [] },
            restoreSnapshot: { [weak self] id in
                guard let self else { throw AppSafetyError.backupUnavailable }
                return try await restoreSnapshot(id: id)
            },
            loadDiagnosticReport: { [weak self] in
                guard let self else { return "" }
                return await makeDiagnosticReport()
            },
            shareDiagnosticReport: { _ in
                // 화면의 ShareLink가 실제 공유를 맡습니다. 이 경계는
                // 마스킹된 텍스트가 UI 밖으로 나가는 지점만 표시합니다.
            },
            loadSubscriptionStatus: { try await services.loadSubscriptionStatus() },
            loadDecryptedBackupPlan: { try await services.loadDecryptedBackupPlan() },
            startDecryptedBackup: {
                _ = try await services.runDecryptedBackup(
                    conflictPolicy: .keepBoth
                ) { _ in }
            },
            saveSettings: { [weak self] newSettings in await self?.applySettings(newSettings) },
            snoozeSubscriptionAlert: { try await services.snoozeSubscriptionAlert() },
            runDecryptedBackup: { conflictPolicy, progress in
                try await services.runDecryptedBackup(
                    conflictPolicy: conflictPolicy,
                    progress: progress
                )
            },
            cancelDecryptedBackup: { await services.cancelDecryptedBackup() },
            logout: { [weak self] in
                await self?.removeSnapshots()
                try await services.performLogout(
                    extensionIntegration: extensionIntegration
                )
            },
            saveSubscriptionExpiryDate: { try await services.saveSubscriptionExpiryDate($0) },
            clearActivityLog: { await AppActivityLog.store.clear() },
            loadUpdateStatus: { [weak self] in
                await self?.checkForUpdate() ?? "새 버전을 확인하지 못했어요."
            },
            loadReleases: { [weak self] in try await self?.loadReleases() ?? [] },
            installRelease: { [weak self] release in
                guard let self else { throw AppSafetyError.backupUnavailable }
                return try await installRelease(release)
            }
        )
    }

    func applySettings(_ newSettings: SafetySettings) {
        if newSettings.receivesTestReleases != settings.receivesTestReleases {
            // 받을 버전을 바꾸면 하루를 기다리지 않고 다시 확인합니다.
            defaults.removeObject(forKey: DefaultsKey.lastUpdateCheckAt)
        }
        settings = newSettings
        defaults.set(newSettings.isBiometricLockEnabled, forKey: DefaultsKey.biometricLockEnabled)
        defaults.set(newSettings.autoLockInterval.rawValue, forKey: DefaultsKey.autoLockInterval)
        defaults.set(newSettings.theme.rawValue, forKey: DefaultsKey.theme)
        defaults.set(newSettings.fontSize.rawValue, forKey: DefaultsKey.fontSize)
        defaults.set(newSettings.noteAutoHideSeconds, forKey: DefaultsKey.noteAutoHideSeconds)
        defaults.set(newSettings.receivesTestReleases, forKey: DefaultsKey.receivesTestReleases)
        let wasLocked = lockMachine.isLocked
        lockMachine = AppLockStateMachine(
            isEnabled: newSettings.isBiometricLockEnabled,
            interval: newSettings.autoLockInterval
        )
        if wasLocked, newSettings.isBiometricLockEnabled {
            lockMachine.lockNow()
        }
    }

    /// 백그라운드 전환을 상태 머신에 알립니다(자동 잠금 타이머 시작).
    func noteBackgrounded() {
        lockMachine.appDidEnterBackground(now: Date())
    }

    /// 포그라운드 복귀를 알립니다. 자동 잠금 시간이 지났으면 잠깁니다.
    func noteForegrounded() {
        _ = lockMachine.appWillEnterForeground(now: Date())
    }

    /// Face ID·Touch ID나 기기 암호로 본인인지 확인합니다.
    func confirmIdentity(reason: String) async throws -> Bool {
        isAuthenticating = true
        defer { isAuthenticating = false }
        return try await biometricAdapter.authenticate(reason: reason)
    }

    /// 생체 인증으로 잠금을 풉니다.
    func authenticate() async {
        guard isLocked, !isAuthenticating else { return }
        do {
            guard try await confirmIdentity(reason: "CloudVault 잠금을 풀기 위해 본인 확인이 필요해요.") else {
                lockErrorMessage = "본인 확인에 실패했어요. 다시 시도해 주세요."
                return
            }
            lockMachine.unlock()
            lockErrorMessage = nil
        } catch {
            lockErrorMessage = (error as? LocalizedError)?.errorDescription
                ?? "본인 확인에 실패했어요. 다시 시도해 주세요."
        }
    }

    /// 공유 시트로 받은 파일을 올립니다. 실패하면 받은 파일을 남겨 두고 다음에 다시 합니다.
    func checkShareQueueHandoff() async {
        guard !isUploadingShares, let queue = AppSharedStorage.shareQueue else {
            return
        }
        isUploadingShares = true
        defer {
            isUploadingShares = false
            recheckClaimedSharesLater(in: queue)
        }
        pendingShareCount = (try? queue.unclaimed().count) ?? 0
        guard pendingShareCount > 0, extensionIntegration.isAuthenticated else {
            return
        }
        do {
            try await services.uploadSharedItems(from: queue)
        } catch {
            AppActivityLog.logFailure(category: .transfer, action: "공유로 받은 파일 올리기", error: error)
        }
        pendingShareCount = (try? queue.unclaimed().count) ?? 0
    }

    /// 익스텐션이 올리다 꺼지면 점유가 만료된 뒤 앱이 이어받도록, 점유된 항목이 있으면 한 번 더 확인합니다.
    private func recheckClaimedSharesLater(in queue: ShareUploadQueue) {
        guard shareRecheckTask == nil,
              let pendingCount = try? queue.pending().count,
              let unclaimedCount = try? queue.unclaimed().count,
              pendingCount > unclaimedCount
        else {
            return
        }
        shareRecheckTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ShareUploadQueue.claimLifetime + 1))
            self?.shareRecheckTask = nil
            await self?.checkShareQueueHandoff()
        }
    }

    func dismissPendingShareNotice() {
        pendingShareCount = 0
    }

    // MARK: - 설정 저장 변환

    private static func loadSettings(from defaults: UserDefaults) -> SafetySettings {
        SafetySettings(
            isBiometricLockEnabled: defaults.bool(forKey: DefaultsKey.biometricLockEnabled),
            autoLockInterval: AutoLockInterval(
                rawValue: defaults.integer(forKey: DefaultsKey.autoLockInterval)
            ) ?? .immediate,
            theme: SafetyTheme(
                rawValue: defaults.string(forKey: DefaultsKey.theme) ?? ""
            ) ?? .system,
            fontSize: SafetyFontSize(
                rawValue: defaults.string(forKey: DefaultsKey.fontSize) ?? ""
            ) ?? .normal,
            noteAutoHideSeconds: defaults.object(forKey: DefaultsKey.noteAutoHideSeconds) as? Int ?? 10,
            receivesTestReleases: defaults.bool(forKey: DefaultsKey.receivesTestReleases)
        )
    }
}

/// 앱 안전장치 연결 오류입니다.
enum AppSafetyError: Error, LocalizedError {
    case backupUnavailable
    case releasesUnavailable

    var errorDescription: String? {
        switch self {
        case .backupUnavailable:
            "백업 저장 공간을 열지 못했어요. 앱을 다시 실행해 주세요."
        case .releasesUnavailable:
            "버전 목록을 불러오지 못했어요. 인터넷 연결을 확인하고 잠시 뒤 다시 시도해 주세요."
        }
    }
}
