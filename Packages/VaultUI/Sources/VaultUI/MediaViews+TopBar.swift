import SwiftUI
import VaultCore

/// 미디어 뷰어의 사진·동영상 위쪽 막대입니다.
///
/// 시스템 내비게이션 막대 대신 뷰어 화면 안에 직접 그립니다. 막대가 화면 내용과
/// 같은 뷰 계층에 있어 쓸어 숨기기·다시 보이기를 화면 상태(`hidesChrome`)에 따라
/// 곧바로 반영할 수 있고, 막대 위에서 시작한 손길은 막대에 직접 붙인
/// `DragGesture`가 그대로 받습니다.
struct ViewerTopBar: View {
    let viewModel: MediaViewModel
    let item: VaultBrowserItem
    /// 넓은 화면(아이패드·가로의 맥스 아이폰)에서는 이전/다음 단추를 함께 보여 줍니다.
    let showsPreviousNext: Bool
    let directShareURL: URL?
    /// 막대를 위로 쓸어올렸을 때 부릅니다. 다른 제스처·본문 상태와 관계없이 늘 막대를 숨깁니다.
    let onSwipeUp: () -> Void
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
        // 단추 사이의 빈 곳(여백·제목 옆)에서도 쓸기를 받도록 막대 전체를 손길 영역으로 만듭니다.
        // 최소 이동 12pt 뒤에만 인식하므로 단추·메뉴 누르기는 그대로 통과합니다.
        .contentShape(Rectangle())
        .highPriorityGesture(swipeUpGesture)
    }

    /// 막대 위를 위로 쓸어올리면 다른 무엇에도 막히지 않고 늘 막대를 숨깁니다.
    private var swipeUpGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onEnded { value in
                let translation = ViewerChromeSwipePoint(
                    x: Double(value.translation.width),
                    y: Double(value.translation.height)
                )
                if ViewerChromeSwipe.barSwipe(translation: translation, isChromeHidden: false) == .hide {
                    onSwipeUp()
                }
            }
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
    /// 오버레이는 안전 영역 안에 놓이므로 안전 영역 높이를 더하지 않습니다. 더하면 막대가 두 배로
    /// 내려와 시스템 플레이어의 PiP 단추를 덮습니다(1.0.18, 기기에서 확인).
    /// 막대 뒤에는 위쪽 영역만큼 투명한 쓸기 스트립을 깔아, 막대 바로 아래 여백에서
    /// 시작한 쓸기·누르기도 UIKit으로 그려지는 사진·동영상 본문에 막히지 않고 받습니다.
    @ViewBuilder
    var viewerTopBarOverlay: some View {
        if usesCustomTopBar, !viewModel.hidesChrome, let item = viewModel.currentItem {
            ZStack(alignment: .top) {
                topBarSwipeStrip(isVideo: item.kind == .video)
                ViewerTopBar(
                    viewModel: viewModel,
                    item: item,
                    showsPreviousNext: horizontalSizeClass == .regular,
                    directShareURL: shareURL,
                    onSwipeUp: hideChrome,
                    onClose: closeViewer,
                    onSaveToPhotos: saveCurrentToPhotos,
                    onShare: shareCurrentOriginal,
                    onDownload: downloadCurrentItem,
                    onInfo: { showsInfo = true }
                )
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(.move(edge: .top).combined(with: .opacity))
            .zIndex(2)
        }
    }

    /// 막대가 숨겨진 동안 상태 표시줄 바로 아래 가운데에 두는 작은 복귀 손잡이입니다.
    ///
    /// 맨 위 베젤 바깥에서 쓸면 iOS 알림 센터가 내려오므로, 그보다 살짝 아래
    /// (안전 영역 아래 6pt)의 얇은 알약을 누르거나 아래로 쓸어 막대를 다시 꺼냅니다.
    /// 바가 보이면 사라집니다.
    @ViewBuilder
    var viewerChromeGrabHandleOverlay: some View {
        if showsChromeGrabHandle {
            chromeGrabHandle
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.opacity)
                .zIndex(3)
        }
    }

    /// 숨긴 막대의 복귀 손잡이를 보여 줄지 여부입니다.
    private var showsChromeGrabHandle: Bool {
        usesCustomTopBar && viewModel.hidesChrome && !viewModel.isMiniPlayer
            && !viewModel.isInfoSheetPresented
    }

    /// 숨긴 막대를 꺼내는 작은 손잡이입니다. 보이는 모습은 36x4pt 반투명 알약이고,
    /// 손가락이 닿기 쉽도록 누를 수 있는 영역만 96x44pt로 넓혔습니다.
    private var chromeGrabHandle: some View {
        Color.clear
            .frame(width: 96, height: 44)
            .overlay(alignment: .top) {
                Capsule()
                    .fill(.white.opacity(0.5))
                    .frame(width: 36, height: 4)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .padding(.top, 6)
            }
            .contentShape(Rectangle())
            .onTapGesture { showChrome() }
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onEnded { value in
                        let translation = ViewerChromeSwipePoint(
                            x: Double(value.translation.width),
                            y: Double(value.translation.height)
                        )
                        if ViewerChromeSwipe.barSwipe(translation: translation, isChromeHidden: true) == .show {
                            showChrome()
                        }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("위쪽 막대 보기")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { showChrome() }
    }

    /// 위쪽 막대 주변 영역(안전 영역 위쪽 + 막대 여유)에 깔아, 보이는 막대를 위로 쓸어
    /// 숨기는 손길과 막대 밖 빈 곳을 누르는 손길을 본문 위에서 직접 받습니다.
    /// 사진을 확대한 동안에는 사진 이동에 맡기도록 손길을 받지 않습니다.
    /// 동영상에서는 바로 아래 시스템 단추(PiP·AirPlay·소리)를 가리지 않게 막대 높이까지만 깝니다.
    private func topBarSwipeStrip(isVideo: Bool) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: isVideo ? SystemVideoPlayer.topBarHeight : ViewerChromeSwipe.topZoneHeight(safeAreaTop: 0))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onEnded { value in
                        let translation = ViewerChromeSwipePoint(
                            x: Double(value.translation.width),
                            y: Double(value.translation.height)
                        )
                        if ViewerChromeSwipe.barSwipe(translation: translation, isChromeHidden: false) == .hide {
                            hideChrome()
                        }
                    }
            )
            .onTapGesture { hideChrome() }
            .allowsHitTesting(!viewModel.isPhotoZoomed)
            .accessibilityHidden(true)
    }

    /// 뷰어를 담은 컨테이너 뷰에 다는 UIKit 쓸기 인식기입니다.
    var chromeSwipeProbe: ViewerChromeSwipeProbe {
        ViewerChromeSwipeProbe(
            isEnabled: usesCustomTopBar && !viewModel.isMiniPlayer && !viewModel.isChromePinned
                && !viewModel.isInfoSheetPresented,
            isChromeHidden: viewModel.hidesChrome,
            isZoomed: viewModel.isPhotoZoomed,
            onAction: handleChromeSwipe
        )
    }

    /// 위쪽 막대를 즉시 숨깁니다.
    func hideChrome() {
        guard !viewModel.hidesChrome else {
            return
        }
        withAnimation { viewModel.hidesChrome = true }
    }

    /// 위쪽 막대를 애니메이션과 함께 다시 보여 줍니다.
    func showChrome() {
        guard viewModel.hidesChrome else {
            return
        }
        withAnimation { viewModel.hidesChrome = false }
    }

    /// 위쪽 막대 쓸기를 애니메이션과 함께 반영합니다.
    func handleChromeSwipe(_ action: ViewerChromeSwipe) {
        switch action {
        case .hide:
            hideChrome()
        case .show:
            showChrome()
        case .none:
            break
        }
    }

    /// 현재 사진·동영상을 사진 앱에 저장하기 전에 확인 창을 띄웁니다.
    ///
    /// 무거운 동영상은 복호화해서 옮기므로 바로 저장하지 않고, 파일 이름과 크기를 보여 주고 물은 뒤에 시작합니다.
    func saveCurrentToPhotos() {
        guard viewModel.currentItem != nil, !viewModel.isExportingOriginal else {
            return
        }
        showsSaveConfirmation = true
    }

    /// 화면 위쪽의 진행 안내 문구입니다. 사진 앱 저장은 진행률·취소 단추가 따로 있어 빼 둡니다.
    var progressMessage: String? {
        if viewModel.isWaitingForContent {
            "불러오는 중…"
        } else if viewModel.isPreparingShare {
            "공유할 파일을 준비하는 중… \(Int(viewModel.shareProgress * 100))%"
        } else {
            nil
        }
    }

    /// 화면 위쪽의 진행 안내입니다. 사진 앱 저장 중에는 진행률과 즉시 취소 단추를 함께 보여 줍니다.
    @ViewBuilder
    var viewerProgressOverlay: some View {
        if viewModel.isSavingToPhotos {
            saveProgressBanner
                .padding(.top, progressTopPadding)
        } else if let progressMessage {
            LoadingBadge(message: progressMessage)
                .padding(.top, progressTopPadding)
        }
    }

    /// 진행 안내를 띄울 높이입니다. 동영상에서는 위쪽 막대 바로 아래의 시스템 단추(PiP·AirPlay·소리)를 가리지 않게 더 내립니다.
    private var progressTopPadding: CGFloat {
        guard usesCustomTopBar else {
            return 12
        }
        return viewModel.currentItem?.kind == .video ? 120 : 64
    }

    /// 사진 앱에 저장하는 동안 보여 주는 진행률과 취소 단추입니다.
    var saveProgressBanner: some View {
        let fraction = min(max(viewModel.saveProgress, 0), 1)
        return HStack(spacing: 12) {
            ProgressView()
                .progressViewStyle(.circular)
            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.isCancellingSave ? "취소하는 중…" : "사진 앱에 저장하는 중… \(Int((fraction * 100).rounded()))%")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .fixedSize()
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 112)
            }
            Button {
                viewModel.cancelSaveToPhotos()
            } label: {
                Text("취소")
                    .font(.footnote.weight(.bold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.18), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isCancellingSave)
            .opacity(viewModel.isCancellingSave ? 0.4 : 1)
            .accessibilityLabel("사진 앱에 저장 취소")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
    }

    /// 사진 앱 저장 확인 창에 보여 줄 파일 이름과 크기입니다.
    var photoSaveConfirmationMessage: String {
        guard let item = viewModel.currentItem else {
            return ""
        }
        var lines = [item.name]
        if item.size > 0 {
            lines.append(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
        }
        lines.append("보관함의 원본을 복호화해서 사진 앱에 복사합니다. 시간이 걸리고 저장 공간을 많이 쓸 수 있어요.")
        return lines.joined(separator: "\n")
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

/// 뷰어의 안내 창(오류·저장 완료·저장 확인·저장 취소·내려받기)과 저장 결과 반영을 묶은 수정자입니다.
///
/// 안내 창이 늘면서 `MediaViewerView` 본문의 수정자 사슬이 한 식으로는 너무 길어져
/// 타입 검사가 오래 걸렸습니다. 안내 창만 따로 빼 본문 식을 가볍게 유지합니다.
struct ViewerNoticeAlerts: ViewModifier {
    let viewModel: MediaViewModel
    let errorPresented: Binding<Bool>
    let showsSavedNotice: Binding<Bool>
    let showsSaveConfirmation: Binding<Bool>
    let showsSaveCancelledNotice: Binding<Bool>
    let showsDownloadNotice: Binding<Bool>
    let downloadLocation: String
    let saveConfirmationMessage: String

    func body(content: Content) -> some View {
        content
            .alert("문제가 생겼어요", isPresented: errorPresented) {
                Button("확인") { viewModel.dismissError() }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
            .alert("저장했어요", isPresented: showsSavedNotice) {
                Button("확인", role: .cancel) {}
            } message: {
                Text("사진 앱에서 확인할 수 있어요.")
            }
            // 무거운 동영상은 복호화해서 사진 앱에 복사하므로, 실행 전에 파일과 크기를 보여 주고 묻습니다.
            .alert("사진 앱에 저장할까요?", isPresented: showsSaveConfirmation) {
                Button("사진 앱에 저장") {
                    viewModel.startSaveToPhotos()
                }
                Button("취소", role: .cancel) {}
            } message: {
                Text(saveConfirmationMessage)
            }
            .alert("저장을 취소했어요", isPresented: showsSaveCancelledNotice) {
                Button("확인", role: .cancel) {}
            } message: {
                Text("사진 앱에 저장하던 작업을 멈췄어요. 사진 앱에는 아무것도 추가되지 않았어요.")
            }
            .onChange(of: viewModel.saveOutcome) { _, outcome in
                switch outcome {
                case .saved:
                    showsSavedNotice.wrappedValue = true
                case .cancelled:
                    showsSaveCancelledNotice.wrappedValue = true
                case .failed, .none:
                    break
                }
            }
            .alert("내려받기를 시작했어요", isPresented: showsDownloadNotice) {
                Button("확인", role: .cancel) {}
            } message: {
                Text("저장 위치: \(downloadLocation)\n전송 탭에서 진행 상황을 보고 폴더를 열 수 있어요.")
            }
    }
}

/// "불러오는 중…"처럼 기다림을 알리는 안내입니다. 금방 끝나는 일에는 깜빡이지 않도록 조금 늦게 나타납니다.
private struct LoadingBadge: View {
    let message: String

    @State private var isShown = false

    var body: some View {
        ProgressView(message)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(false)
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                isShown = true
            }
    }
}
