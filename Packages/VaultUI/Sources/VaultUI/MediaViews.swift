import SwiftUI
import VaultCore

/// 미디어 뷰어 루트입니다. 현재 항목 종류에 따라 갤러리·플레이어·문서
/// 뷰어로 분기합니다. iPhone과 iPad 모두 같은 화면을 쓰고, 넓은 화면에서는
/// 이전/다음 버튼과 키보드 단축키를 함께 제공합니다.
public struct MediaViewerView: View {
    @Bindable var viewModel: MediaViewModel
    var onClose: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var hidesBars = false
    @State private var shareURL: URL?
    @State private var showsSavedNotice = false
    @State private var showsDownloadNotice = false
    @State private var downloadLocation = ""

    public init(viewModel: MediaViewModel, onClose: (() -> Void)? = nil) {
        self.viewModel = viewModel
        self.onClose = onClose
    }

    public var body: some View {
        Group {
            if let item = viewModel.currentItem {
                content(for: item)
            } else {
                ContentUnavailableView {
                    Label("열린 항목 없음", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("보관함에서 사진이나 동영상을 열면 여기에 표시돼요.")
                }
            }
        }
        .navigationTitle(viewModel.currentItem?.name ?? "미디어")
        .toolbar(barsHidden ? .hidden : .visible, for: .navigationBar)
        .toolbarColorScheme(isPhotoOrVideo ? .dark : nil, for: .navigationBar)
        .statusBarHidden(barsHidden)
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
                        .disabled(viewModel.isSavingToPhotos)
                        .accessibilityLabel("사진 앱에 저장")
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
                if viewModel.isLoading {
                    ProgressView("불러오는 중…")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 12)
                        .accessibilityLabel("내용을 불러오는 중")
                } else if viewModel.isSavingToPhotos {
                    ProgressView("사진 앱에 저장하는 중…")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 12)
                        .accessibilityLabel("사진 앱에 저장하는 중")
                }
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
            .task(id: viewModel.currentItem?.id) {
                shareURL = nil
                await viewModel.loadCurrentContent()
                shareURL = await viewModel.localFileURL()
            }
            .onDisappear {
                viewModel.saveResume()
            }
    }

    @ViewBuilder
    private func content(for item: VaultBrowserItem) -> some View {
        switch item.kind {
        case .image, .video:
            PhotoGalleryView(viewModel: viewModel, hidesBars: $hidesBars)
        case .audio:
            AudioPlayerView(viewModel: viewModel)
        case .document where MediaViewModel.isPDF(item):
            PDFViewerView(viewModel: viewModel)
        case .text:
            TextViewerView(viewModel: viewModel)
        case .folder, .document, .archive, .app, .unknown:
            QuickLookBoundaryView(viewModel: viewModel)
        }
    }

    private var isPhotoOrVideo: Bool {
        viewModel.currentItem?.kind == .image || viewModel.currentItem?.kind == .video
    }

    /// 사진은 탭해서 숨기고, 동영상은 폰을 가로로 돌리면 숨깁니다.
    private var barsHidden: Bool {
        switch viewModel.currentItem?.kind {
        case .image: hidesBars
        case .video: verticalSizeClass == .compact
        default: false
        }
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
    private func closeViewer() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }
}

/// 재생 위치 슬라이더와 시간 표시입니다. 동영상·오디오 플레이어가 공유합니다.
struct MediaSeekBar: View {
    @Bindable var viewModel: MediaViewModel
    @State private var scrubPosition: Double?

    var body: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { scrubPosition ?? viewModel.position },
                    set: { scrubPosition = $0 }
                ),
                in: 0 ... max(viewModel.duration, 1),
                onEditingChanged: { editing in
                    if !editing, let scrubPosition {
                        viewModel.seek(to: scrubPosition)
                        viewModel.saveResume()
                        self.scrubPosition = nil
                    }
                }
            )
            .disabled(viewModel.duration <= 0)
            .accessibilityLabel("재생 위치")
            .accessibilityValue(
                "\(MediaViewModel.timeText(scrubPosition ?? viewModel.position)) / "
                    + MediaViewModel.timeText(viewModel.duration)
            )

            HStack {
                Text(MediaViewModel.timeText(scrubPosition ?? viewModel.position))
                Spacer()
                Text(viewModel.duration > 0 ? MediaViewModel.timeText(viewModel.duration) : "--:--")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }
}

/// 재생 속도 메뉴입니다.
struct MediaRateMenu: View {
    @Bindable var viewModel: MediaViewModel

    var body: some View {
        Menu {
            ForEach(PlaybackPreferences.supportedRates, id: \.self) { rate in
                Button {
                    viewModel.setRate(rate)
                } label: {
                    if viewModel.preferences.rate == rate {
                        Label(Self.rateTitle(rate), systemImage: "checkmark")
                    } else {
                        Text(Self.rateTitle(rate))
                    }
                }
                .accessibilityLabel("재생 속도 \(Self.rateTitle(rate))")
            }
        } label: {
            Label(Self.rateTitle(viewModel.preferences.rate), systemImage: "gauge.with.dots.needle.33percent")
                .font(.callout.monospacedDigit())
        }
        .accessibilityLabel("재생 속도, 현재 \(Self.rateTitle(viewModel.preferences.rate))")
    }

    static func rateTitle(_ rate: Double) -> String {
        if rate == rate.rounded() {
            return "\(Int(rate))배속"
        }
        return String(format: "%g배속", rate)
    }
}

/// 자막·오디오 트랙 메뉴입니다.
struct MediaTrackMenus: View {
    @Bindable var viewModel: MediaViewModel

    var body: some View {
        Menu {
            Button {
                viewModel.selectSubtitle(trackID: nil)
            } label: {
                trackLabel(title: "자막 끄기", isSelected: viewModel.preferences.subtitleTrackID == nil)
            }
            ForEach(viewModel.subtitleOptions) { option in
                Button {
                    viewModel.selectSubtitle(trackID: option.id)
                } label: {
                    trackLabel(
                        title: option.title,
                        isSelected: viewModel.preferences.subtitleTrackID == option.id
                    )
                }
            }
            if viewModel.subtitleOptions.isEmpty {
                Text("자막 트랙 없음")
                    .foregroundStyle(.secondary)
            }
        } label: {
            Label("자막", systemImage: "captions.bubble")
        }
        .accessibilityLabel("자막 선택")

        Menu {
            Button {
                viewModel.selectAudio(trackID: nil)
            } label: {
                trackLabel(title: "기본 오디오", isSelected: viewModel.preferences.audioTrackID == nil)
            }
            ForEach(viewModel.audioOptions) { option in
                Button {
                    viewModel.selectAudio(trackID: option.id)
                } label: {
                    trackLabel(
                        title: option.title,
                        isSelected: viewModel.preferences.audioTrackID == option.id
                    )
                }
            }
            if viewModel.audioOptions.isEmpty {
                Text("오디오 트랙 없음")
                    .foregroundStyle(.secondary)
            }
        } label: {
            Label("오디오", systemImage: "speaker.wave.2")
        }
        .accessibilityLabel("오디오 트랙 선택")
    }

    @ViewBuilder
    private func trackLabel(title: String, isSelected: Bool) -> some View {
        if isSelected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }
}

/// 이전/다음 곡·항목 버튼과 재생 버튼을 묶은 공용 재생 컨트롤입니다.
struct MediaPlaybackControls: View {
    @Bindable var viewModel: MediaViewModel
    var showsTrackMenus = false

    var body: some View {
        VStack(spacing: 12) {
            MediaSeekBar(viewModel: viewModel)

            HStack(spacing: 28) {
                Button {
                    viewModel.previous()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.title3)
                }
                .disabled(!viewModel.canGoPrevious)
                .accessibilityLabel("이전 항목")

                Button {
                    viewModel.togglePlay()
                } label: {
                    Image(systemName: viewModel.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 56))
                }
                .accessibilityLabel(viewModel.isPlaying ? "일시정지" : "재생")
                .keyboardShortcut(.space, modifiers: [])

                Button {
                    viewModel.next()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.title3)
                }
                .disabled(!viewModel.canGoNext)
                .accessibilityLabel("다음 항목")
            }

            HStack(spacing: 20) {
                MediaRateMenu(viewModel: viewModel)
                if showsTrackMenus {
                    MediaTrackMenus(viewModel: viewModel)
                }
                Spacer()
            }
        }
        .task(id: viewModel.isPlaying) {
            // 목 재생 타이머입니다. 스트리밍 URL이 있으면 `tick`은 아무것도 하지
            // 않고, 실제 플레이어(`MediaStreamPlayer`)가 위치를 알려줍니다.
            while viewModel.isPlaying, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else {
                    return
                }
                viewModel.tick(elapsed: 0.5)
            }
        }
    }
}
