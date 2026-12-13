import SwiftUI
import VaultCore

/// PRD 4.1 디자인 토큰입니다. 브랜드 컬러는 데스크톱 원본 `#2C62D6`을 계승합니다.
public enum CloudVaultDesignTokens {
    public static let primaryAccentHex = "#2C62D6"
    public static let darkPrimaryAccentHex = "#4C82F7"

    /// 라이트 모드 브랜드 컬러(`#2C62D6`)입니다.
    public static let primaryAccent = Color(red: 44.0 / 255.0, green: 98.0 / 255.0, blue: 214.0 / 255.0)
    /// 다크 모드 브랜드 컬러(`#4C82F7`)입니다.
    public static let darkPrimaryAccent = Color(red: 76.0 / 255.0, green: 130.0 / 255.0, blue: 247.0 / 255.0)
    /// 성공 상태 컬러입니다(라이트 `#17703F` / 다크 `#2A9D5C`).
    public static let success = Color(red: 23.0 / 255.0, green: 112.0 / 255.0, blue: 63.0 / 255.0)
    public static let darkSuccess = Color(red: 42.0 / 255.0, green: 157.0 / 255.0, blue: 92.0 / 255.0)
    /// 경고 상태 컬러입니다(라이트 `#8A5300` / 다크 `#D9912A`).
    public static let warning = Color(red: 138.0 / 255.0, green: 83.0 / 255.0, blue: 0.0)
    public static let darkWarning = Color(red: 217.0 / 255.0, green: 145.0 / 255.0, blue: 42.0 / 255.0)
    /// 위험 상태 컬러입니다(라이트 `#B3261E` / 다크 `#D0443B`).
    public static let danger = Color(red: 179.0 / 255.0, green: 38.0 / 255.0, blue: 30.0 / 255.0)
    public static let darkDanger = Color(red: 208.0 / 255.0, green: 68.0 / 255.0, blue: 59.0 / 255.0)

    /// 현재 색상 모드에 맞는 브랜드 컬러를 돌려줍니다.
    public static func primaryAccent(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? darkPrimaryAccent : primaryAccent
    }

    /// 현재 색상 모드에 맞는 성공 컬러를 돌려줍니다.
    public static func success(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? darkSuccess : success
    }

    /// 현재 색상 모드에 맞는 경고 컬러를 돌려줍니다.
    public static func warning(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? darkWarning : warning
    }

    /// 현재 색상 모드에 맞는 위험 컬러를 돌려줍니다.
    public static func danger(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? darkDanger : danger
    }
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
