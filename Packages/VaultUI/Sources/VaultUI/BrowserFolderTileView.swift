import SwiftUI
import VaultCore

/// 폴더 타일입니다. 안의 첫 4개 사진·동영상을 2×2로 보여 주고, 없으면 폴더 아이콘을 둡니다.
///
/// 아직 열지 않은 폴더는 기기 색인에서 미리보기를 찾습니다.
struct BrowserFolderTileView: View {
    let viewModel: BrowserViewModel
    let folder: VaultBrowserItem
    let cellSize: Double
    /// 즐겨찾기 폴더처럼 보여 줄 그림이 정해져 있으면 넘깁니다.
    var fixedPreviews: [VaultBrowserItem]?
    var tint = VaultFileKind.folder.tintColor
    @State private var indexedPreviews: [VaultBrowserItem] = []

    private var previews: [VaultBrowserItem] {
        if let fixedPreviews {
            return fixedPreviews
        }
        let loaded = viewModel.folderPreviewItems(for: folder)
        guard loaded.isEmpty, viewModel.preferences.folderPreviewsEnabled else {
            return loaded
        }
        return viewModel.isHidden(folder) ? indexedPreviews : indexedPreviews.filter { !viewModel.isHidden($0) }
    }

    var body: some View {
        Group {
            if previews.isEmpty {
                Image(systemName: folder.kind.systemImage)
                    .font(.system(size: cellSize * 0.34))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
            } else if previews.count < 4 {
                // 네 칸을 다 채우지 못하면 빈칸 대신 첫 그림을 표지로 씁니다.
                thumbnail(previews[0], size: cellSize)
            } else {
                previewGrid
            }
        }
        .frame(width: cellSize, height: cellSize)
        .background(CloudVaultDesignTokens.raisedSurface)
        .clipShape(RoundedRectangle(cornerRadius: BrowserItemIcon.cornerRadius(cellSize)))
        .overlay(alignment: .bottomLeading) {
            if !previews.isEmpty {
                Image(systemName: "folder.fill")
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .padding(8)
                    .accessibilityHidden(true)
            }
        }
        .task(id: folder.id) {
            guard fixedPreviews == nil else { return }
            indexedPreviews = await viewModel.actions.folderPreviewItems(folder.path)
        }
    }

    private var previewGrid: some View {
        let slotSize = (cellSize - 2) / 2
        return Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            ForEach([0, 2], id: \.self) { row in
                GridRow {
                    thumbnail(previews[row], size: slotSize)
                    thumbnail(previews[row + 1], size: slotSize)
                }
            }
        }
    }

    private func thumbnail(_ item: VaultBrowserItem, size: Double) -> some View {
        BrowserThumbnailView(viewModel: viewModel, item: item, size: size, cornerRadius: 0)
            .accessibilityHidden(true)
    }
}
