import SwiftUI

/// 바탕색 위에 카드로 묶은 목록입니다. 앱의 모든 목록이 함께 씁니다.
struct VaultList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        List {
            Group { content }
                .listRowBackground(CloudVaultDesignTokens.surface)
        }
        .vaultBackground()
    }
}

extension View {
    func vaultBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(CloudVaultDesignTokens.background.ignoresSafeArea())
    }

    /// 카드 목록 안에서 바탕에 그대로 놓이는 줄입니다.
    func plainListRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// 아이콘 보기의 칸 배치입니다. 남는 폭 없이 화면을 채웁니다.
struct BrowserGridLayout: Equatable {
    static let spacing: CGFloat = 10
    static let margin: CGFloat = 16

    let columnCount: Int
    let cellSize: CGFloat

    init(width: CGFloat, minimumCellSize: CGFloat) {
        let available = width - Self.margin * 2 + Self.spacing
        columnCount = max(1, Int(available / (minimumCellSize + 16)))
        cellSize = max(minimumCellSize / 2, available / CGFloat(columnCount) - Self.spacing)
    }

    var columns: [GridItem] {
        Array(repeating: GridItem(.fixed(cellSize), spacing: Self.spacing, alignment: .top), count: columnCount)
    }
}

/// 하나만 고르는 알약 모양 단추입니다.
struct VaultChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(isSelected ? CloudVaultDesignTokens.onAccent : Color.primary)
                .background(
                    isSelected ? CloudVaultDesignTokens.primaryAccent : CloudVaultDesignTokens.surface,
                    in: Capsule()
                )
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
