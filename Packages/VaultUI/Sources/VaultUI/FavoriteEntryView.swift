import SwiftUI
import VaultCore

/// 즐겨찾기 화면의 한 칸입니다. `cellSize`가 없으면 목록의 한 줄입니다.
struct FavoriteEntryView: View {
    let viewModel: BrowserViewModel
    let entry: FavoriteEntry
    let cellSize: Double?
    let transition: Namespace.ID
    /// 선택 모드가 아니면 `nil`입니다.
    let isSelected: Bool?

    var body: some View {
        if let cellSize {
            cell(cellSize)
        } else {
            row
        }
    }

    private func cell(_ cellSize: Double) -> some View {
        VStack(spacing: 8) {
            picture(cellSize)
                .frame(width: cellSize, height: cellSize)
                .overlay(alignment: .topTrailing) { selectionMark.padding(4) }
            Text(entry.item.name)
                .font(.footnote)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.center)
            if entry.isMissing {
                Text("찾을 수 없음")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: cellSize)
    }

    private var row: some View {
        HStack(spacing: 12) {
            selectionMark
            if hasThumbnail {
                BrowserThumbnailView(viewModel: viewModel, item: entry.item, size: 44)
                    .matchedTransitionSource(id: entry.id, in: transition)
            } else {
                icon(size: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.item.name)
                    .lineLimit(1)
                Text(rowDetail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if entry.item.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(minHeight: 48)
    }

    @ViewBuilder
    private func picture(_ cellSize: Double) -> some View {
        if let folderID = entry.folderID {
            BrowserFolderTileView(
                viewModel: viewModel,
                folder: entry.item,
                cellSize: cellSize,
                fixedPreviews: viewModel.favoriteFolderPreviews(folderID: folderID),
                tint: CloudVaultDesignTokens.favoriteStar
            )
        } else if entry.item.isDirectory {
            BrowserFolderTileView(viewModel: viewModel, folder: entry.item, cellSize: cellSize)
        } else if hasThumbnail {
            BrowserThumbnailView(viewModel: viewModel, item: entry.item, size: cellSize)
                .matchedTransitionSource(id: entry.id, in: transition)
        } else {
            icon(size: cellSize)
        }
    }

    private func icon(size: Double) -> some View {
        BrowserItemIcon(
            kind: entry.item.kind,
            size: size,
            tint: entry.folderID == nil ? nil : CloudVaultDesignTokens.favoriteStar
        )
        .matchedTransitionSource(id: entry.id, in: transition)
    }

    @ViewBuilder
    private var selectionMark: some View {
        if let isSelected {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                .background(.background, in: Circle())
        }
    }

    /// 크기를 모르는 항목은 그림을 받을 수 없습니다.
    private var hasThumbnail: Bool {
        entry.isResolved && (entry.item.kind == .image || entry.item.kind == .video)
    }

    private var rowDetail: String {
        if entry.folderID != nil {
            return "즐겨찾기 폴더"
        }
        if entry.isMissing {
            return "보관함에서 찾을 수 없음"
        }
        return entry.isResolved ? entry.item.detailText : entry.item.path
    }
}
