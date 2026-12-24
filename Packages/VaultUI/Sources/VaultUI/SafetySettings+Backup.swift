import Foundation
import VaultCore

/// 안전 스냅샷에 넣는 앱 설정입니다.
public extension SafetySettings {
    static let backupFileName = "settings.json"

    func backupData() throws -> Data {
        try JSONEncoder().encode(
            SettingsBackup(
                biometricLockEnabled: isBiometricLockEnabled,
                autoLockIntervalSeconds: autoLockInterval.rawValue,
                theme: theme.rawValue,
                fontSize: fontSize.rawValue,
                noteAutoHideSeconds: noteAutoHideSeconds,
                receivesTestReleases: receivesTestReleases
            )
        )
    }

    /// 모르는 값이 있으면 기본값으로 바꾸지 않고 오류를 던집니다.
    init(backupData: Data) throws {
        let backup = try JSONDecoder().decode(SettingsBackup.self, from: backupData)
        guard let autoLockInterval = AutoLockInterval(rawValue: backup.autoLockIntervalSeconds),
              let theme = SafetyTheme(rawValue: backup.theme),
              let fontSize = SafetyFontSize(rawValue: backup.fontSize)
        else {
            throw SafetyBackupError.corruptedSnapshot(Self.backupFileName)
        }
        self.init(
            isBiometricLockEnabled: backup.biometricLockEnabled,
            autoLockInterval: autoLockInterval,
            theme: theme,
            fontSize: fontSize,
            noteAutoHideSeconds: backup.noteAutoHideSeconds,
            receivesTestReleases: backup.receivesTestReleases ?? false
        )
    }
}

/// 예전 스냅샷과 같은 키를 씁니다.
private struct SettingsBackup: Codable {
    var biometricLockEnabled: Bool
    var autoLockIntervalSeconds: Int
    var theme: String
    var fontSize: String
    var noteAutoHideSeconds: Int
    /// 1.0.31까지의 스냅샷에는 없습니다.
    var receivesTestReleases: Bool?
}
