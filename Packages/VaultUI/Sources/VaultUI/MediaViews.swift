import SwiftUI
import VaultCore

/// 미디어 뷰어 루트입니다. 현재 항목 종류에 따라 갤러리·플레이어·문서
/// 뷰어로 분기합니다. iPhone과 iPad 모두 같은 화면을 쓰고, 넓은 화면에서는
/// 이전/다음 버튼과 키보드 단축키를 함께 제공합니다.
public struct MediaViewerView: View {
    @Bindable var viewModel: MediaViewModel
    var onClose: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverEnabled
    @Environment(\.fallbackVideoPlayer) private var fallbackVideoPlayer
    @State var shareURL: URL?
    @State var sharedOriginal: SharedOriginal?
    @State var shareTask: Task<Void, Never>?
    @State var showsSavedNotice = false
    @State var showsDownloadNotice = false
    @State var downloadLocation = ""
    /// 항목 정보 시트를 띄웠는지 여부입니다. 정보 단추는 위쪽 막대(`ViewerTopBar`)에 있습니다.
    @State var showsInfo = false

    public init(viewModel: MediaViewModel, onClose: (() -> Void)? = nil) {
        self.viewModel = viewModel
        self.onClose = onClose
    }

    public var body: some View {
        Group {
            if let item = viewModel.currentItem {
                content(for: item)
                    .sheet(isPresented: $viewModel.isChromePinned) {
                        PlaybackOptionsSheet(viewModel: viewModel)
                    }
            } else {
                ContentUnavailableView {
                    Label("열린 항목 없음", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("보관함에서 사진이나 동영상을 열면 여기에 표시돼요.")
                }
            }
        }
        .onChange(of: viewModel.closeRequestCount) { _, _ in closeViewer() }
        .navigationTitle(viewModel.currentItem?.name ?? "미디어")
        // 사진·동영상은 시스템 막대를 늘 숨기고 직접 그린 위쪽 막대(`viewerTopBarOverlay`)를
        // 쓴다. 막대를 쓸어 숨기거나 꺼낼 때 시스템 막대 표시 상태가 늦게 따라오거나 무시되는
        // 일 없이 화면 상태(`hidesChrome`)를 그대로 반영하게 한다.
        .toolbar(usesCustomTopBar ? .hidden : .visible, for: .navigationBar)
        .toolbarColorScheme(isPhotoOrVideo ? .dark : nil, for: .navigationBar)
        .preferredColorScheme(usesCustomTopBar ? ColorScheme.dark : nil)
        .statusBarHidden(barsHidden)
        // 재생 막대를 만지다가 앱이 내려가거나 바뀌지 않도록, 홈 막대는 두 번 쓸어야 움직입니다.
        .defersSystemGestures(on: viewModel.currentItem?.kind == .video ? .bottom : [])
        .accessibilityAction(.escape) { closeViewer() }
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        closeViewer()
                    } label: {
                        Label("닫기", systemImage: "xmark")
                    }
                    .accessibilityLabel("뷰어 닫기")
                    .keyboardShortcut(.cancelAction)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if horizontalSizeClass == .regular {
                        previousNextButtons
                    }
                    if viewModel.currentItem?.kind == .video {
                        QualityMenu(viewModel: viewModel)
                        PlaybackOptionsMenu(viewModel: viewModel)
                    }
                    if let item = viewModel.currentItem, item.kind == .image || item.kind == .video {
                        Button {
                            Task {
                                if await viewModel.saveToPhotos() {
                                    showsSavedNotice = true
                                }
                            }
                        } label: {
                            Label("사진 앱에 저장", systemImage: "square.and.arrow.down")
                        }
                        .disabled(viewModel.isExportingOriginal)
                        .accessibilityLabel("사진 앱에 저장")
                        if viewModel.actions.exportFile != nil {
                            Button {
                                shareTask = Task {
                                    sharedOriginal = await viewModel.prepareShareFile().map(SharedOriginal.init)
                                }
                            } label: {
                                Label("공유", systemImage: "square.and.arrow.up")
                            }
                            .disabled(viewModel.isExportingOriginal)
                        }
                    }
                    if viewModel.canDownload, viewModel.currentItem != nil {
                        Button {
                            Task {
                                if let location = await viewModel.downloadCurrentItem() {
                                    downloadLocation = location
                                    showsDownloadNotice = true
                                }
                            }
                        } label: {
                            Label("내려받기", systemImage: "arrow.down.circle")
                        }
                    }
                    if let shareURL {
                        ShareLink(item: shareURL) {
                            Label("공유", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityLabel("공유")
                    }
                }
            }
            .overlay(alignment: .top) {
                if let progressMessage {
                    ProgressView(progressMessage)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, usesCustomTopBar ? 64 : 12)
                }
            }
            // 사진·동영상 위쪽 막대를 화면 안에 직접 그려 쓸어 숨기기·다시 보이기를 바로 반영합니다.
            .overlay(alignment: .top) {
                viewerTopBarOverlay
            }
            // 막대를 숨긴 동안에는 상태 표시줄 바로 아래 작은 손잡이를 보여 주어,
            // 맨 위 베젤(알림 센터)을 건드리지 않고 탭하거나 쓸어 내려 막대를 꺼내게 합니다.
            .overlay(alignment: .top) {
                viewerChromeGrabHandleOverlay
            }
            .sheet(isPresented: $showsInfo) {
                if let item = viewModel.currentItem {
                    PhotoInfoSheet(item: item)
                        .presentationDetents([.medium, .large])
                }
            }
            .onChange(of: showsInfo) { _, isShowing in
                viewModel.isInfoSheetPresented = isShowing
            }
            .sheet(item: $sharedOriginal) { original in
                ShareSheet(url: original.url)
                    .presentationDetents([.medium, .large])
            }
            .alert("문제가 생겼어요", isPresented: errorPresented) {
                Button("확인") { viewModel.dismissError() }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
            .alert("저장했어요", isPresented: $showsSavedNotice) {
                Button("확인", role: .cancel) {}
            } message: {
                Text("사진 앱에서 확인할 수 있어요.")
            }
            .alert("내려받기를 시작했어요", isPresented: $showsDownloadNotice) {
                Button("확인", role: .cancel) {}
            } message: {
                Text("저장 위치: \(downloadLocation)\n전송 탭에서 진행 상황을 보고 폴더를 열 수 있어요.")
            }
            .task(id: chromeAutoHideKey) {
                guard chromeAutoHideKey.isWaiting else {
                    return
                }
                try? await Task.sleep(for: .seconds(Self.chromeAutoHideSeconds))
                if !Task.isCancelled {
                    withAnimation { viewModel.hidesChrome = true }
                }
            }
            .task(id: viewModel.currentItem?.id) {
                shareURL = nil
                await viewModel.loadCurrentContent(reopensStream: false)
                shareURL = await viewModel.localFileURL()
                await viewModel.preloadNeighbors()
            }
            .onDisappear {
                viewModel.saveResume()
                // 뷰어를 닫으면 남은 원본을 받지 않습니다.
                shareTask?.cancel()
            }
            // 위쪽 막대를 위로 쓸면 숨기고, 아래로 쓸면 다시 보여 줍니다.
            // SwiftUI 제스처는 UIKit으로 그려지는 사진·동영상 본문(TabView 페이지·확대
            // 스크롤 뷰·AVPlayerViewController·VLC 화면) 위의 손길을 받지 못하므로,
            // 이 뷰어를 담은 컨테이너 뷰에 UIKit 팬 인식기를 직접 답니다(`ViewerChromeSwipeProbe`).
            // 막대와 그 주변 스트립은 `ViewerTopBar`·`topBarSwipeStrip`의 SwiftUI `DragGesture`가 따로 받습니다.
            .background { chromeSwipeProbe.allowsHitTesting(false) }
    }

    private var progressMessage: String? {
        if viewModel.isLoading {
            "불러오는 중…"
        } else if viewModel.isSavingToPhotos {
            "사진 앱에 저장하는 중…"
        } else if viewModel.isPreparingShare {
            "공유할 파일을 준비하는 중… \(Int(viewModel.shareProgress * 100))%"
        } else {
            nil
        }
    }

    @ViewBuilder
    private func content(for item: VaultBrowserItem) -> some View {
        switch item.kind {
        case .image, .video:
            PhotoGalleryView(viewModel: viewModel)
        case .document where MediaViewModel.isPDF(item):
            PDFViewerView(viewModel: viewModel)
        case .text:
            TextViewerView(viewModel: viewModel)
        case .audio where fallbackVideoPlayer.supports(item):
            fallbackVideoPlayer.content(viewModel)
        case .folder, .document, .archive, .app, .audio, .unknown:
            QuickLookBoundaryView(viewModel: viewModel)
        }
    }

    var isPhotoOrVideo: Bool {
        viewModel.currentItem?.kind == .image || viewModel.currentItem?.kind == .video
    }

    /// 사진과 동영상은 화면을 누르거나 잠시 두면 위쪽 막대를 숨기고, 다시 누르면 보여 줍니다.
    private var barsHidden: Bool {
        isPhotoOrVideo && viewModel.hidesChrome
    }

    /// 손대지 않으면 이만큼(초) 뒤에 위쪽 막대를 숨깁니다.
    private static let chromeAutoHideSeconds = 10

    private struct ChromeAutoHideKey: Equatable {
        let itemID: String?
        let isWaiting: Bool
    }

    /// 사진을 보거나 동영상이 재생되는 동안에만 기다립니다. 멈춘 동영상과 VoiceOver, 메뉴를 연 동안에는 숨기지 않습니다.
    private var chromeAutoHideKey: ChromeAutoHideKey {
        let kind = viewModel.currentItem?.kind
        let isWatching = kind == .image || (kind == .video && viewModel.isPlaying)
        return ChromeAutoHideKey(
            itemID: viewModel.currentItem?.id,
            isWaiting: isWatching && !viewModel.hidesChrome && !isVoiceOverEnabled
                && !viewModel.isChromePinned && !viewModel.isInfoSheetPresented
        )
    }

    @ViewBuilder
    private var previousNextButtons: some View {
        Button {
            viewModel.previous()
        } label: {
            Label("이전 항목", systemImage: "chevron.left")
        }
        .disabled(!viewModel.canGoPrevious)
        .accessibilityLabel("이전 항목")
        .keyboardShortcut(.leftArrow, modifiers: [])

        Button {
            viewModel.next()
        } label: {
            Label("다음 항목", systemImage: "chevron.right")
        }
        .disabled(!viewModel.canGoNext)
        .accessibilityLabel("다음 항목")
        .keyboardShortcut(.rightArrow, modifiers: [])
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.dismissError() } }
        )
    }

    /// 상태는 닫힌 뒤에 여는 쪽이 비웁니다. 먼저 비우면 돌아갈 썸네일을 찾지 못합니다.
    ///
    /// PiP 창이 떠 있으면 보던 영상이 꺼지지 않도록 작은 화면으로 내립니다.
    func closeViewer() {
        if viewModel.streamPlayer.isPictureInPictureActive, !viewModel.isMiniPlayer {
            viewModel.minimize()
            return
        }
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }
}
