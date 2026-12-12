import SwiftUI
import VaultCore

public enum CloudVaultDesignTokens {
    public static let primaryAccentHex = "#2C62D6"
    public static let darkPrimaryAccentHex = "#4C82F7"
}

/// M0 골격 화면입니다. 실제 탐색기와 설정 화면은 이후 마일스톤에서 교체합니다.
public struct CloudVaultPlaceholderView: View {
    public init() {}

    public var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield")
                .font(.system(size: 48))
                .accessibilityHidden(true)
            Text("CloudVault")
                .font(.largeTitle.bold())
            Text("암호화 보관함을 준비하고 있어요.")
                .font(.body)
                .multilineTextAlignment(.center)
            Text(VaultCoreModule.appGroupIdentifier)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
    }
}
