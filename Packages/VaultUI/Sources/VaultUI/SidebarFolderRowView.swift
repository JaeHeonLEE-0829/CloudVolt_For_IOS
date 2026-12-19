import SwiftUI
import VaultCore

/// 아이패드 사이드바의 폴더 한 줄입니다. 깊이만큼 들여 쓰고, 화살표로 펼치고 접습니다.
struct SidebarFolderRowView: View {
    let row: SidebarFolderRow
    let isCurrent: Bool
    let isExpanded: Bool
    let canExpand: Bool
    let isLoading: Bool
    let onOpen: () -> Void
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onToggle) {
                Group {
                    if isLoading, isExpanded {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                }
                .frame(width: 28, height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(.secondary)
            .opacity(canExpand ? 1 : 0)
            .disabled(!canExpand)
            .accessibilityLabel(isExpanded ? "\(row.folder.name) 접기" : "\(row.folder.name) 펼치기")

            Button(action: onOpen) {
                Label(row.folder.name, systemImage: isCurrent ? "folder.fill" : "folder")
                    .fontWeight(isCurrent ? .semibold : .regular)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(.primary)
            .accessibilityLabel("\(row.folder.name) 폴더 열기")
            .accessibilityHint("열려 있는 폴더를 다시 누르면 하위 폴더를 접거나 펼쳐요")
        }
        // 아래 폴더일수록 안쪽에서 시작하고, 왼쪽 세로줄로 어느 폴더 안인지 보여 줍니다.
        .padding(.leading, CGFloat(min(row.depth, 8)) * 18)
        .overlay(alignment: .leading) {
            HStack(spacing: 0) {
                ForEach(0 ..< min(row.depth, 8), id: \.self) { _ in
                    Rectangle()
                        .fill(Color.secondary.opacity(0.3))
                        .frame(width: 1)
                        .padding(.leading, 13)
                        .padding(.trailing, 4)
                }
            }
            .accessibilityHidden(true)
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
        .listRowBackground(isCurrent ? SidebarHighlight() : nil)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// 사이드바에서 지금 보고 있는 줄의 바탕입니다.
struct SidebarHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(CloudVaultDesignTokens.primaryAccent.opacity(0.18))
            .padding(.horizontal, 6)
    }
}
