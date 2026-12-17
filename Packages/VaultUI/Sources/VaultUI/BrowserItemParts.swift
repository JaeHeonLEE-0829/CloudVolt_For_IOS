import SwiftUI
import VaultCore

/// 종류 아이콘입니다. 보관함과 즐겨찾기가 함께 씁니다.
struct BrowserItemIcon: View {
    let kind: VaultFileKind
    let size: Double
    var tint: Color?

    var body: some View {
        Image(systemName: kind.systemImage)
            .font(.system(size: size * 0.8))
            .foregroundStyle(tint ?? kind.tintColor)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// 분류 제목입니다. 누르면 접거나 펼칩니다.
struct BrowserGroupHeader: View {
    let group: BrowserItemGroup
    let onToggle: () -> Void

    var body: some View {
        if !group.title.isEmpty {
            Button(action: onToggle) {
                HStack {
                    Text(group.title)
                        .font(.headline)
                    Image(systemName: group.isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption)
                    Spacer()
                    Text("\(group.items.count)개")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(group.title) 그룹 \(group.isCollapsed ? "펼치기" : "접기")")
        }
    }
}

extension VaultBrowserItem {
    /// 이름 아래에 보여 줄 종류·크기·수정일입니다.
    var detailText: String {
        var parts = [kind.koreanTitle]
        if !isDirectory {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if let modifiedAt {
            parts.append(modifiedAt.formatted(date: .abbreviated, time: .omitted))
        }
        return parts.joined(separator: " · ")
    }
}
