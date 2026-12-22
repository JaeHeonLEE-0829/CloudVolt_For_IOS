import ImageIO
import SwiftUI
import UIKit
import VaultCore

/// 사진과 동영상을 넘겨 보는 갤러리입니다.
///
/// `TabView(.page)`를 쓰지 않습니다. `TabView(.page)`는 화면이 열리거나 다시 나타날 때
/// 사용자가 넘기지 않았는데도 선택 값을 첫 페이지나 이웃 페이지로 되돌려 써, 다른 영상이
/// 한 프레임 번쩍이거나 페이지가 제멋대로 옮겨 다녔습니다(1.0.15 실기기 녹화). 그래서
/// 이 갤러리는 **지금 항목 한 페이지 만을** 마운트하고, 좌우 쓸기는 `GallerySwipeArea`가
/// 직접 받아 이웃 항목으로만 옮깁니다. 뷰어를 다시 열어도 `currentID` 페이지만 즉시 그려지고
/// 이웃 페이지의 `onAppear`·내용 불러오기는 실행되지 않습니다.
struct PhotoGalleryView: View {
    @Bindable var viewModel: MediaViewModel
    @Environment(\.fallbackVideoPlayer) private var fallbackVideoPlayer

    var body: some View {
        ZStack {
            Color.black
            if !viewModel.isMiniPlayer, let item = currentGalleryItem {
                page(item)
                    .id(item.id)
            }
        }
        .background(
            GallerySwipeArea(
                // 작은 화면일 때와 사진을 확대한 동안에는 페이지 넘김을 받지 않습니다.
                isEnabled: !viewModel.isMiniPlayer && !viewModel.isPhotoZoomed,
                onSwipe: { direction in
                    viewModel.swipeGallery(direction)
                }
            )
        )
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
    }

    /// 지금 보고 있는 사진·동영상 항목입니다. 다른 종류의 항목은 갤러리 페이지가 아닙니다.
    private var currentGalleryItem: VaultBrowserItem? {
        guard let item = viewModel.currentItem, item.kind == .image || item.kind == .video else {
            return nil
        }
        return item
    }

    /// 동영상은 준비될 때까지 대표 장면이 보이도록 그 위에 플레이어를 얹습니다.
    private func page(_ item: VaultBrowserItem) -> some View {
        ZStack {
            // 막대를 숨기거나 보일 때 사진이 움직이지 않도록 화면 전체를 기준으로 맞춥니다.
            // 사진을 한 번 누르면 위쪽 막대를 숨기거나 보여 줍니다.
            ZoomablePhotoView(viewModel: viewModel, item: item) {
                withAnimation { viewModel.hidesChrome.toggle() }
            }
            .ignoresSafeArea()
            if item.kind == .video {
                // 옆에 자막 파일이 있거나 시스템 플레이어가 영상 트랙을 그리지 못하는 동영상은
                // 바깥 자막과 모든 코덱을 읽을 수 있는 VLC 화면으로 엽니다.
                if fallbackVideoPlayer.handles(item, viewModel: viewModel) || !viewModel.externalSubtitles(for: item).isEmpty {
                    fallbackVideoPlayer.content(viewModel)
                        .ignoresSafeArea()
                } else {
                    VideoPlayerView(viewModel: viewModel, itemID: item.id, allowsFallback: fallbackVideoPlayer.isAvailable)
                        .ignoresSafeArea()
                }
            }
        }
    }
}

/// 갤러리 본문 위에서 손가락 가로 쓸기를 받아 이전·다음 페이지로 넘기는 UIKit 인식기입니다.
///
/// `ZoomingImageScrollView`·`AVPlayerLayer`처럼 UIKit으로 그려지는 본문 위의 손길도 받아야 하므로
/// 뷰어를 담은 컨테이너 뷰에 팬 인식기를 직접 답니다. 세로 쓸기(동영상 닫기·위쪽 막대 꺼내기)와
/// 확대한 사진 옮기기는 다른 인식기에 맡기고, 가로로 뚜렷하게 움직인 손길만 페이지 넘김으로 봅니다.
private struct GallerySwipeArea: UIViewRepresentable {
    /// 지금 페이지 넘김을 받을지 여부입니다(작은 화면·확대 중에는 끕니다).
    let isEnabled: Bool
    /// 페이지 넘김 방향이 정해졌을 때 부릅니다.
    let onSwipe: (GallerySwipeDirection) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_: ProbeView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onSwipe = onSwipe
    }

    static func dismantleUIView(_ view: ProbeView, coordinator: Coordinator) {
        view.coordinator = nil
        coordinator.attach(to: nil)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = true {
            didSet {
                recognizer.isEnabled = isEnabled
            }
        }

        var onSwipe: ((GallerySwipeDirection) -> Void)?

        private let recognizer = UIPanGestureRecognizer()

        override init() {
            super.init()
            recognizer.addTarget(self, action: #selector(didPan))
            recognizer.maximumNumberOfTouches = 1
            // 단추 누르기와 손가락을 막지 않습니다.
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
        }

        /// 손길을 받을 뷰어 컨테이너에 인식기를 답니다. `nil`이면 뗍니다.
        func attach(to container: UIView?) {
            guard recognizer.view !== container else {
                return
            }
            recognizer.view?.removeGestureRecognizer(recognizer)
            container?.addGestureRecognizer(recognizer)
        }

        @objc private func didPan(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, isEnabled else {
                return
            }
            let translation = pan.translation(in: pan.view)
            let velocity = pan.velocity(in: pan.view)
            let pageWidth = Double(pan.view?.bounds.width ?? 0)
            guard let direction = GallerySwipeDetector.direction(
                translation: ViewerChromeSwipePoint(x: Double(translation.x), y: Double(translation.y)),
                velocity: ViewerChromeSwipePoint(x: Double(velocity.x), y: Double(velocity.y)),
                pageWidth: pageWidth
            ) else {
                return
            }
            onSwipe?(direction)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return false
            }
            let translation = pan.translation(in: nil)
            let velocity = pan.velocity(in: nil)
            return GallerySwipeDetector.shouldBegin(
                translation: ViewerChromeSwipePoint(x: Double(translation.x), y: Double(translation.y)),
                velocity: ViewerChromeSwipePoint(x: Double(velocity.x), y: Double(velocity.y))
            )
        }

        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
        ) -> Bool {
            // 사진 확대 스크롤 뷰·동영상 쓸어 닫기·위쪽 막대 쓸기와 함께 인식합니다.
            // 세로·확대 동작은 각 인식기의 판정이 맡고, 이 인식기는 가로 페이지 넘김만 합니다.
            true
        }

        /// 재생 단추·막대 같은 UIKit 컨트롤 위에서 시작한 손길은 페이지 넘김으로 받지 않습니다.
        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UIControl {
                    return false
                }
                view = current.superview
            }
            return true
        }
    }

    /// 자신이 화면에 붙으면 뷰어 컨테이너를 찾아 인식기를 답니다.
    final class ProbeView: UIView {
        weak var coordinator: Coordinator? {
            didSet {
                attachIfPossible()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachIfPossible()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attachIfPossible()
        }

        /// 창 바로 아래의 가장 바깥 조상(이 뷰어를 담은 화면 컨테이너)에 인식기를 답니다.
        /// 화면에서 빠지면 뗍니다. 창 전체에는 달지 않습니다.
        func attachIfPossible() {
            guard let coordinator else {
                return
            }
            guard window != nil else {
                coordinator.attach(to: nil)
                return
            }
            var container: UIView?
            var current = superview
            while let view = current, !(view is UIWindow) {
                container = view
                current = view.superview
            }
            coordinator.attach(to: container)
        }
    }
}

/// 사진 한 장입니다. 동영상은 재생하기 전까지 대표 장면을 보여 줍니다.
struct ZoomablePhotoView: View {
    @Bindable var viewModel: MediaViewModel
    let item: VaultBrowserItem
    let onTap: () -> Void

    @State private var image: UIImage?
    @State private var animation: AnimatedImageSource?
    @State private var needsOriginal = false
    @State private var hasOriginal = false

    private var isCurrent: Bool {
        viewModel.gallery.currentID == item.id
    }

    var body: some View {
        Group {
            if let image {
                ZoomableImageView(
                    name: item.name,
                    image: image,
                    animation: animation,
                    isCurrent: isCurrent,
                    onZoom: { needsOriginal = item.kind == .image },
                    onTap: onTap,
                    onZoomChanged: { zoomed in viewModel.setPhotoZoomed(zoomed) }
                )
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.id) {
            let cached = await viewModel.cachedThumbnailData(for: item)
            await showPreview(cached)
            let data = await viewModel.thumbnailData(for: item)
            if data != cached {
                await showPreview(data)
            }
        }
        // 원본은 움직일 수 있는 그림(GIF, WebP 등)을 보고 있거나 사진을 확대했을 때만 받아 데이터를 아낍니다.
        .task(id: isCurrent && (item.mayAnimate || needsOriginal)) {
            guard isCurrent, item.mayAnimate || needsOriginal, !hasOriginal,
                  let data = await viewModel.originalImageData(for: item), !Task.isCancelled
            else {
                return
            }
            if let original = await Self.decode(data), !Task.isCancelled {
                image = original
                hasOriginal = true
            }
            // 확장자가 아니라 파일 내용으로 판단해, 움직이는 WebP·APNG도 GIF처럼 재생합니다.
            if Self.isAnimated(data) {
                animation = AnimatedImageSource(data: data)
            }
        }
    }

    /// 원본이 먼저 왔으면 흐린 미리보기로 되돌리지 않습니다.
    private func showPreview(_ data: Data?) async {
        guard let preview = await data.flatMap(UIImage.init(data:))?.byPreparingForDisplay(),
              !Task.isCancelled, !hasOriginal
        else {
            return
        }
        image = preview
    }

    /// 장면이 여러 개인 움직이는 그림인지 여부입니다. 여러 쪽짜리 TIFF나 아이콘 묶음은 뺍니다.
    private nonisolated static func isAnimated(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 1,
              let type = CGImageSourceGetType(source) as String?
        else {
            return false
        }
        return [
            "com.compuserve.gif", "public.png", "org.webmproject.webp", "public.heics", "public.avif", "public.avis",
        ].contains(type)
    }

    /// 화면보다 충분히 큰 4096px까지만 풀어 메모리를 지킵니다.
    private nonisolated static func decode(_ data: Data) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 4_096,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: item.kind.systemImage)
                .font(.system(size: 64))
                .foregroundStyle(.white.opacity(0.7))
                .accessibilityHidden(true)
            Text(item.name)
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

/// 사진과 동영상의 파일 정보 시트입니다.
struct PhotoInfoSheet: View {
    let item: VaultBrowserItem

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VaultList {
                Section("파일") {
                    LabeledContent("이름", value: item.name)
                    LabeledContent("종류", value: item.kind.koreanTitle)
                    LabeledContent(
                        "크기",
                        value: ByteCountFormatter.string(
                            fromByteCount: item.size,
                            countStyle: .file
                        )
                    )
                    LabeledContent("위치", value: item.path)
                    if let modifiedAt = item.modifiedAt {
                        LabeledContent(
                            "수정일",
                            value: modifiedAt.formatted(date: .abbreviated, time: .shortened)
                        )
                    }
                }
            }
            .navigationTitle("정보")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("완료") { dismiss() }
                            .accessibilityLabel("정보 닫기")
                    }
                }
        }
    }
}
