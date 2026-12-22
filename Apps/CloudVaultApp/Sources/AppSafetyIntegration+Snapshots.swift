import Foundation
import VaultCore
import VaultUI

/// 앱 설정과 즐겨찾기의 안전 스냅샷입니다. 만들기, 되돌리기, 지우기를 맡습니다.
extension AppSafetyIntegration {
    /// App Group 컨테이너 하위 안전 백업 저장소입니다.
    private func backupStore() -> SafetyBackupStore {
        let container = AppSharedStorage.container
        return SafetyBackupStore(
            directory: container.appendingPathComponent("SafetyBackups", isDirectory: true),
            freeBytesProvider: {
                let values = try? container.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                return values?.volumeAvailableCapacityForImportantUsage ?? .max
            }
        )
    }

    func loadSnapshots() throws -> [SafetySnapshot] {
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

    func createSnapshot() throws -> [SafetySnapshot] {
        try saveSnapshot(reason: .manual)
        return try loadSnapshots()
    }

    /// 새 빌드를 처음 켰거나 오늘 백업이 없으면 만듭니다. 앱을 켜거나 다시 열 때 부릅니다.
    func createSnapshotIfNeeded() {
        guard extensionIntegration.isAuthenticated else {
            return
        }
        let info = AppBuildInfo(infoDictionary: Bundle.main.infoDictionary)
        let build = "\(info.version) (\(info.build))"
        do {
            let automaticReason = try backupStore().automaticReason(
                build: build,
                lastBuild: defaults.string(forKey: DefaultsKey.lastBackupBuild),
                now: Date()
            )
            guard let reason = automaticReason else {
                return
            }
            try saveSnapshot(reason: reason)
            defaults.set(build, forKey: DefaultsKey.lastBackupBuild)
        } catch {
            AppActivityLog.logFailure(category: .app, action: "안전 스냅샷 만들기", error: error)
        }
    }

    /// 스냅샷을 모두 읽어 확인하고 지금 상태를 백업한 뒤에만 바꿉니다.
    func restoreSnapshot(id: String) async throws -> SafetySettings {
        guard let browserViewModel else {
            throw AppSafetyError.backupUnavailable
        }
        let files = try backupStore().restoreFiles(snapshotID: id)
        guard let settingsFile = files.first(where: { $0.name == SafetySettings.backupFileName }) else {
            throw SafetyBackupError.corruptedSnapshot(id)
        }
        var restoredSettings = try SafetySettings(backupData: settingsFile.data)
        // 되돌리기로 켜져 있던 앱 잠금이 말없이 풀리지 않게 합니다.
        if settings.isBiometricLockEnabled {
            restoredSettings.isBiometricLockEnabled = true
        }
        // 예전 스냅샷에는 설정만 들어 있습니다.
        let restoredBrowserState = try files
            .first(where: { $0.name == BrowserStateBackup.fileName })
            .map { try JSONDecoder().decode(BrowserStateBackup.self, from: $0.data) }
        try saveSnapshot(reason: .beforeRestore)
        applySettings(restoredSettings)
        if let restoredBrowserState {
            await browserViewModel.restore(restoredBrowserState)
        }
        AppActivityLog.log(category: .app, message: "안전 스냅샷으로 되돌림")
        return settings
    }

    /// 스냅샷에는 즐겨찾기 이름이 들어 있어 로그아웃하면 남기지 않습니다.
    func removeSnapshots() {
        do {
            try backupStore().removeAll()
        } catch {
            AppActivityLog.logFailure(category: .app, action: "안전 스냅샷 지우기", error: error)
        }
    }

    private func saveSnapshot(reason: BackupReason) throws {
        guard let browserViewModel else {
            throw AppSafetyError.backupUnavailable
        }
        let store = backupStore()
        _ = try store.createSnapshot(
            reason: reason,
            files: [
                LocalStateFile(name: SafetySettings.backupFileName, data: settings.backupData()),
                LocalStateFile(
                    name: BrowserStateBackup.fileName,
                    data: JSONEncoder().encode(browserViewModel.stateBackup)
                ),
            ],
            now: Date()
        )
        _ = try? store.prune()
    }
}
