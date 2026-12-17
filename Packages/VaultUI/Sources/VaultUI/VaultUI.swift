import SwiftUI
import UIKit
import VaultCore

/// PRD 4.1 디자인 토큰입니다. 색은 밝은 화면과 어두운 화면 값을 함께 가집니다.
public enum CloudVaultDesignTokens {
    public static let primaryAccentHex = "#2C55C8"
    public static let darkPrimaryAccentHex = "#9DB9FF"

    /// 버튼과 선택 표시의 색입니다.
    public static let primaryAccent = dynamic(light: 0x2C55C8, dark: 0x9DB9FF)
    /// `primaryAccent`로 채운 버튼 위의 글자색입니다.
    public static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x0A1020)
    /// 화면 바탕입니다.
    public static let background = dynamic(light: 0xEEF1F8, dark: 0x0A1020)
    /// 바탕 위에 놓는 카드입니다.
    public static let surface = dynamic(light: 0xFFFFFF, dark: 0x141C30)
    /// 카드 위에 놓는 아이콘 칸입니다.
    public static let raisedSurface = dynamic(light: 0xE2E8F5, dark: 0x1F2A47)
    /// 즐겨찾기 별과 암호화 자물쇠입니다.
    public static let favoriteStar = dynamic(light: 0x946A18, dark: 0xDCB96F)

    /// 성공 상태 컬러입니다(라이트 `#17703F` / 다크 `#2A9D5C`).
    public static let success = Color(red: 23.0 / 255.0, green: 112.0 / 255.0, blue: 63.0 / 255.0)
    public static let darkSuccess = Color(red: 42.0 / 255.0, green: 157.0 / 255.0, blue: 92.0 / 255.0)
    /// 경고 상태 컬러입니다(라이트 `#8A5300` / 다크 `#D9912A`).
    public static let warning = Color(red: 138.0 / 255.0, green: 83.0 / 255.0, blue: 0.0)
    public static let darkWarning = Color(red: 217.0 / 255.0, green: 145.0 / 255.0, blue: 42.0 / 255.0)
    /// 위험 상태 컬러입니다(라이트 `#B3261E` / 다크 `#D0443B`).
    public static let danger = Color(red: 179.0 / 255.0, green: 38.0 / 255.0, blue: 30.0 / 255.0)
    public static let darkDanger = Color(red: 208.0 / 255.0, green: 68.0 / 255.0, blue: 59.0 / 255.0)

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

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat(hex >> 16 & 0xFF) / 255,
                green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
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
