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
        return loaded.isEmpty && viewModel.preferences.folderPreviewsEnabled ? indexedPreviews : loaded
    }

    var body: some View {
        Group {
            if previews.isEmpty {
                Image(systemName: folder.kind.systemImage)
                    .font(.system(size: cellSize * 0.44))
                    .foregroundStyle(tint)
                    .frame(width: cellSize * 0.55, height: cellSize * 0.55)
                    .accessibilityHidden(true)
            } else {
                previewGrid
            }
        }
        .task(id: folder.id) {
            guard fixedPreviews == nil else { return }
            indexedPreviews = await viewModel.actions.folderPreviewItems(folder.path)
        }
    }

    private var previewGrid: some View {
        let slotSize = cellSize / 2 - 4
        return LazyVGrid(
            columns: [GridItem(.fixed(slotSize)), GridItem(.fixed(slotSize))],
            spacing: 4
        ) {
            ForEach(0 ..< 4, id: \.self) { index in
                if index < previews.count {
                    BrowserThumbnailView(
                        viewModel: viewModel,
                        item: previews[index],
                        size: slotSize
                    )
                    .accessibilityHidden(true)
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.08))
                        .frame(width: slotSize, height: slotSize)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityLabel("\(folder.name) 폴더, 미리보기 \(previews.count)개")
    }
}
