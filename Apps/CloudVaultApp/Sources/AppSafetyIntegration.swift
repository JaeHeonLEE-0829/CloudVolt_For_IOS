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
    /// Share Extension이 적재해 둔 업로드 대기 항목 수입니다.
    private(set) var pendingShareCount = 0
    private(set) var isUploadingShares = false

    @ObservationIgnored
    private var lockMachine: AppLockStateMachine
    @ObservationIgnored
    private let biometricAdapter = BiometricLockAdapter()
    @ObservationIgnored
    let defaults: UserDefaults
    @ObservationIgnored
    let services: AppServiceIntegration
    @ObservationIgnored
    private let extensionIntegration: AppExtensionIntegration

    enum DefaultsKey {
        static let biometricLockEnabled = "safety.biometricLockEnabled"
        static let autoLockInterval = "safety.autoLockInterval"
        static let theme = "safety.theme"
        static let fontSize = "safety.fontSize"
        static let noteAutoHideSeconds = "safety.noteAutoHideSeconds"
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
            logout: {
                try await services.performLogout(
                    extensionIntegration: extensionIntegration
                )
            },
            saveSubscriptionExpiryDate: { try await services.saveSubscriptionExpiryDate($0) },
            clearActivityLog: { await AppActivityLog.store.clear() },
            loadUpdateStatus: { [weak self] in
                await self?.checkForUpdate() ?? "새 버전을 확인하지 못했어요."
            }
        )
    }

    /// App Group 컨테이너 하위 안전 백업 저장소입니다.
    private func backupStore() -> SafetyBackupStore {
        SafetyBackupStore(
            directory: AppSharedStorage.container.appendingPathComponent(
                "SafetyBackups",
                isDirectory: true
            )
        )
    }

    private func loadSnapshots() throws -> [SafetySnapshot] {
        let store = backupStore()
        return try store.listSnapshots().map { metadata in
            SafetySnapshot(
                id: metadata.id,
                createdAt: metadata.createdAt,
                reason: metadata.reason,
                sizeBytes: metadata.totalBytes,
                fileCount: metadata.fileCount,
                isVerified: store.verify(snapshotID: metadata.id)
            )
        }
    }

    private func createSnapshot() throws -> [SafetySnapshot] {
        let store = backupStore()
        // 실연동 지점: 즐겨찾기·전송 큐 등 로컬 상태 파일을 함께 넣으세요.
        let settingsData = try JSONSerialization.data(
            withJSONObject: [
                "biometricLockEnabled": settings.isBiometricLockEnabled,
                "autoLockIntervalSeconds": settings.autoLockInterval.rawValue,
                "theme": settings.theme.rawValue,
                "fontSize": settings.fontSize.rawValue,
                "noteAutoHideSeconds": settings.noteAutoHideSeconds,
            ],
            options: [.sortedKeys]
        )
        _ = try store.createSnapshot(
            reason: .manual,
            files: [LocalStateFile(name: "settings.json", data: settingsData)],
            now: Date()
        )
        return try loadSnapshots()
    }

    func applySettings(_ newSettings: SafetySettings) {
        settings = newSettings
        defaults.set(newSettings.isBiometricLockEnabled, forKey: DefaultsKey.biometricLockEnabled)
        defaults.set(newSettings.autoLockInterval.rawValue, forKey: DefaultsKey.autoLockInterval)
        defaults.set(newSettings.theme.rawValue, forKey: DefaultsKey.theme)
        defaults.set(newSettings.fontSize.rawValue, forKey: DefaultsKey.fontSize)
        defaults.set(newSettings.noteAutoHideSeconds, forKey: DefaultsKey.noteAutoHideSeconds)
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

    /// 생체 인증으로 잠금을 풉니다.
    func authenticate() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            let authenticated = try await biometricAdapter.authenticate(
                reason: "CloudVault 잠금을 풀기 위해 본인 확인이 필요해요."
            )
            guard authenticated else {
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
        defer { isUploadingShares = false }
        pendingShareCount = (try? queue.pending().count) ?? 0
        guard pendingShareCount > 0, extensionIntegration.isAuthenticated else {
            return
        }
        do {
            try await services.uploadSharedItems(from: queue)
        } catch {
            AppActivityLog.logFailure(category: .transfer, action: "공유로 받은 파일 올리기", error: error)
        }
        pendingShareCount = (try? queue.pending().count) ?? 0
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
            noteAutoHideSeconds: defaults.object(forKey: DefaultsKey.noteAutoHideSeconds) as? Int ?? 10
        )
    }
}

/// 앱 안전장치 연결 오류입니다.
enum AppSafetyError: Error, LocalizedError {
    case backupUnavailable

    var errorDescription: String? {
        switch self {
        case .backupUnavailable:
            "백업 저장 공간을 열지 못했어요. 앱을 다시 실행해 주세요."
        }
    }
}
