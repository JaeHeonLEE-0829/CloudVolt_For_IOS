import SwiftUI
import VaultCore

/// 즐겨찾기 탭입니다. 폴더를 열면 안쪽 화면으로 들어가고, 파일은 바로 열립니다.
struct FavoritesView: View {
    @Bindable var viewModel: BrowserViewModel
    @Bindable var mediaViewModel: MediaViewModel
    let onOpenFolder: (_ path: String) -> Void
    let onJump: (SearchJumpTarget) -> Void
    let onOpenMusic: () -> Void

    @State private var openedFolderIDs: [String] = []
    @State private var showsMediaViewer = false
    @Namespace private var viewerTransition

    var body: some View {
        NavigationStack(path: $openedFolderIDs) {
            page(folderID: nil)
                .navigationDestination(for: String.self) { page(folderID: $0) }
        }
        .task(id: viewModel.favorites.items.map(\.itemID)) {
            await viewModel.refreshFavoriteItems()
        }
        .fullScreenCover(isPresented: $showsMediaViewer, onDismiss: {
            // 작은 화면으로 내린 것이면 재생 상태를 남깁니다.
            if !mediaViewModel.isMiniPlayer {
                mediaViewModel.close()
            }
        }, content: {
            NavigationStack {
                MediaViewerView(viewModel: mediaViewModel) {
                    showsMediaViewer = false
                }
            }
            .navigationTransition(.zoom(sourceID: mediaViewModel.currentItem?.id ?? "", in: viewerTransition))
        })
        .alert("즐겨찾기를 바꾸지 못했어요", isPresented: errorPresented) {
            Button("확인") { viewModel.dismissFavoritesError() }
        } message: {
            Text(viewModel.favoritesErrorMessage ?? "")
        }
    }

    private func page(folderID: String?) -> some View {
        FavoriteFolderPage(
            viewModel: viewModel,
            folderID: folderID,
            transition: viewerTransition,
            bottomMargin: mediaViewModel.music.currentItem == nil ? 0 : 72,
            onOpen: open,
            onShowOriginal: showOriginal
        )
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { viewModel.favoritesErrorMessage != nil },
            set: { if !$0 { viewModel.dismissFavoritesError() } }
        )
    }

    private func open(_ entry: FavoriteEntry, among entries: [FavoriteEntry]) {
        let item = entry.item
        if let folderID = entry.folderID {
            openedFolderIDs.append(folderID)
        } else if item.isDirectory {
            onOpenFolder(item.path)
        } else if !entry.isResolved {
            showOriginal(entry)
        } else {
            let files = entries.filter { $0.isResolved && !$0.item.isDirectory }.map(\.item)
            if item.playsInMusicPlayer {
                mediaViewModel.music.play(item, in: files)
                onOpenMusic()
            } else {
                mediaViewModel.open(item: item, in: files.filter { !$0.playsInMusicPlayer })
                showsMediaViewer = true
            }
        }
    }

    private func showOriginal(_ entry: FavoriteEntry) {
        onJump(SearchJumpTarget(
            itemID: entry.id,
            folderPath: VaultPath.parent(of: entry.item.path),
            itemName: entry.item.name
        ))
    }
}
