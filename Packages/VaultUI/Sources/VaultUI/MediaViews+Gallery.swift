import ImageIO
import SwiftUI
import UIKit
import VaultCore

/// 사진과 동영상을 함께 넘겨 보는 갤러리입니다.
struct PhotoGalleryView: View {
    @Bindable var viewModel: MediaViewModel
    @State private var showsInfo = false
    @Environment(\.fallbackVideoPlayer) private var fallbackVideoPlayer

    private var pages: [VaultBrowserItem] {
        viewModel.items.filter { $0.kind == .image || $0.kind == .video }
    }

    var body: some View {
        TabView(selection: selection) {
            ForEach(pages) { item in
                page(item)
                    .tag(item.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsInfo = true
                } label: {
                    Label("정보", systemImage: "info.circle")
                }
                .accessibilityLabel("항목 정보")
            }
        }
        .sheet(isPresented: $showsInfo) {
            if let item = viewModel.currentItem {
                PhotoInfoSheet(item: item)
                    .presentationDetents([.medium, .large])
            }
        }
        // 정보 시트가 열린 동안은 위쪽 막대를 자동으로 숨기거나 쓸어 바꾸지 않습니다.
        .onChange(of: showsInfo) { _, isShowing in
            viewModel.isInfoSheetPresented = isShowing
        }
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
            if item.kind == .video, item.id == viewModel.gallery.currentID {
                // 옆에 자막 파일이 있거나 시스템 플레이어가 영상 트랙을 그리지 못하는 동영상은
                // 바깥 자막과 모든 코덱을 읽을 수 있는 VLC 화면으로 엽니다.
                if fallbackVideoPlayer.handles(item, viewModel: viewModel) || !viewModel.externalSubtitles(for: item).isEmpty {
                    fallbackVideoPlayer.content(viewModel)
                        .ignoresSafeArea()
                } else {
                    VideoPlayerView(viewModel: viewModel, allowsFallback: fallbackVideoPlayer.isAvailable)
                        .ignoresSafeArea()
                }
            }
        }
        .background(PagerInsetFix())
    }

    private var selection: Binding<String> {
        Binding(
            get: { viewModel.gallery.currentID ?? pages.first?.id ?? "" },
            set: { viewModel.goTo(itemID: $0) }
        )
    }
}

/// 페이지를 넘기는 시스템 스크롤 뷰가 안전 영역만큼 페이지를 줄이고 밀어내지 않게 합니다.
///
/// 그대로 두면 재생 막대가 홈 막대와 겹치고, 폰을 돌렸다 세우면 화면이 위로 어긋난 채 남습니다.
private struct PagerInsetFix: UIViewRepresentable {
    final class ProbeView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) {
                ancestor = view.superview
            }
            (ancestor as? UIScrollView)?.contentInsetAdjustmentBehavior = .never
        }
    }

    func makeUIView(context _: Context) -> ProbeView {
        ProbeView()
    }

    func updateUIView(_: ProbeView, context _: Context) {}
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
