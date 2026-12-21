import SwiftUI
import VaultCore

/// 미디어 뷰어의 사진·동영상 위쪽 막대입니다.
///
/// 시스템 내비게이션 막대 대신 뷰어 화면 안에 직접 그립니다. 막대가 화면 내용과
/// 같은 뷰 계층에 있어 쓸어 숨기기·다시 보이기를 화면 상태(`hidesChrome`)에 따라
/// 곧바로 반영할 수 있고, 막대 위에서 시작한 손길도 뷰어 제스처가 그대로 받습니다.
struct ViewerTopBar: View {
    let viewModel: MediaViewModel
    let item: VaultBrowserItem
    /// 넓은 화면(아이패드·가로의 맥스 아이폰)에서는 이전/다음 단추를 함께 보여 줍니다.
    let showsPreviousNext: Bool
    let directShareURL: URL?
    let onClose: () -> Void
    let onSaveToPhotos: () -> Void
    let onShare: () -> Void
    let onDownload: () -> Void
    let onInfo: () -> Void

    private var showsMediaActions: Bool {
        item.kind == .image || item.kind == .video
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .accessibilityLabel("뷰어 닫기")
            .background(.black.opacity(0.45), in: Circle())

            Text(item.name)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 8)

            actionGroup
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    /// 오른쪽에 모아 둔 동작 단추들입니다. 넓은 화면이 아니면 아이콘만 보입니다.
    private var actionGroup: some View {
        HStack(spacing: 0) {
            if showsPreviousNext {
                barButton("이전 항목", systemImage: "chevron.left", action: { viewModel.previous() })
                    .disabled(!viewModel.canGoPrevious)
                barButton("다음 항목", systemImage: "chevron.right", action: { viewModel.next() })
                    .disabled(!viewModel.canGoNext)
            }
            if item.kind == .video {
                QualityMenu(viewModel: viewModel)
                    .frame(minWidth: 44, minHeight: 44)
                PlaybackOptionsMenu(viewModel: viewModel)
                    .frame(minWidth: 44, minHeight: 44)
            }
            if showsMediaActions {
                barButton("사진 앱에 저장", systemImage: "square.and.arrow.down", action: onSaveToPhotos)
                    .disabled(viewModel.isExportingOriginal)
                if viewModel.actions.exportFile != nil {
                    barButton("공유", systemImage: "square.and.arrow.up", action: onShare)
                        .disabled(viewModel.isExportingOriginal)
                }
            }
            if let directShareURL {
                ShareLink(item: directShareURL) {
                    Label("공유", systemImage: "square.and.arrow.up")
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("공유")
            }
            if viewModel.canDownload, viewModel.currentItem != nil {
                barButton("내려받기", systemImage: "arrow.down.circle", action: onDownload)
            }
            if showsMediaActions {
                barButton("항목 정보", systemImage: "info.circle", action: onInfo)
            }
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 2)
        .background(.black.opacity(0.45), in: Capsule())
    }

    private func barButton(
        _ title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }
}

@MainActor
extension MediaViewerView {
    /// 사진·동영상 뷰어인지 여부입니다. 이때는 시스템 내비게이션 막대 대신 직접 그린 위쪽 막대를 씁니다.
    var usesCustomTopBar: Bool {
        isPhotoOrVideo
    }

    /// 화면 위에 띄우는 사진·동영상 뷰어의 위쪽 막대입니다.
    ///
    /// `GeometryReader`의 안전 영역 위쪽 값을 더해, 오버레이가 화면 끝까지 덮든
    /// 안전 영역 안에 놓이든 늘 막대가 노치·상태 표시줄 아래에 오게 합니다.
    @ViewBuilder
    var viewerTopBarOverlay: some View {
        if usesCustomTopBar, !viewModel.hidesChrome, let item = viewModel.currentItem {
            GeometryReader { proxy in
                ViewerTopBar(
                    viewModel: viewModel,
                    item: item,
                    showsPreviousNext: horizontalSizeClass == .regular,
                    directShareURL: shareURL,
                    onClose: closeViewer,
                    onSaveToPhotos: saveCurrentToPhotos,
                    onShare: shareCurrentOriginal,
                    onDownload: downloadCurrentItem,
                    onInfo: { showsInfo = true }
                )
                .padding(.top, proxy.safeAreaInsets.top + 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .zIndex(2)
        }
    }

    /// 화면 전체에 붙이는 위쪽 막대 쓸기 제스처입니다.
    var chromeSwipeGesture: ChromeSwipeGesture {
        ChromeSwipeGesture(
            isEnabled: usesCustomTopBar && !viewModel.isMiniPlayer && !viewModel.isChromePinned
                && !viewModel.isInfoSheetPresented,
            isChromeHidden: viewModel.hidesChrome,
            isZoomed: viewModel.isPhotoZoomed,
            onAction: handleChromeSwipe
        )
    }

    /// 위쪽 막대 쓸기를 애니메이션과 함께 반영합니다.
    func handleChromeSwipe(_ action: ViewerChromeSwipe) {
        switch action {
        case .hide:
            withAnimation { viewModel.hidesChrome = true }
        case .show:
            withAnimation { viewModel.hidesChrome = false }
        case .none:
            break
        }
    }

    /// 현재 사진·동영상을 사진 앱에 저장합니다.
    func saveCurrentToPhotos() {
        Task {
            if await viewModel.saveToPhotos() {
                showsSavedNotice = true
            }
        }
    }

    /// 현재 사진·동영상 원본을 공유 시트로 넘길 파일로 준비합니다.
    func shareCurrentOriginal() {
        shareTask = Task {
            sharedOriginal = await viewModel.prepareShareFile().map(SharedOriginal.init)
        }
    }

    /// 현재 항목을 내려받아 저장 위치 안내를 띄웁니다.
    func downloadCurrentItem() {
        Task {
            if let location = await viewModel.downloadCurrentItem() {
                downloadLocation = location
                showsDownloadNotice = true
            }
        }
    }
}
