import ImageIO
import SwiftUI
import UIKit
import VaultCore

/// 사진과 동영상을 함께 넘겨 보는 갤러리입니다.
struct PhotoGalleryView: View {
    @Bindable var viewModel: MediaViewModel
    /// 사진을 한 번 탭하면 위쪽 막대를 숨기거나 보여 줍니다.
    @Binding var hidesBars: Bool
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
    }

    /// 동영상은 준비될 때까지 대표 장면이 보이도록 그 위에 플레이어를 얹습니다.
    private func page(_ item: VaultBrowserItem) -> some View {
        ZStack {
            // 막대를 숨기거나 보일 때 사진이 움직이지 않도록 화면 전체를 기준으로 맞춥니다.
            ZoomablePhotoView(viewModel: viewModel, item: item) {
                withAnimation { hidesBars.toggle() }
            }
            .ignoresSafeArea()
            if item.kind == .video, item.id == viewModel.gallery.currentID {
                if fallbackVideoPlayer.supports(item) {
                    fallbackVideoPlayer.content(viewModel)
                } else {
                    VideoPlayerView(viewModel: viewModel)
                }
            }
        }
    }

    private var selection: Binding<String> {
        Binding(
            get: { viewModel.gallery.currentID ?? pages.first?.id ?? "" },
            set: { viewModel.goTo(itemID: $0) }
        )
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

    private var isGIF: Bool {
        (item.name as NSString).pathExtension.lowercased() == "gif"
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
                    onTap: onTap
                )
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.id) {
            let data = await viewModel.thumbnailData(for: item)
            let preview = await data.flatMap(UIImage.init(data:))?.byPreparingForDisplay()
            // 원본이 먼저 왔으면 흐린 미리보기로 되돌리지 않습니다.
            if !Task.isCancelled, image == nil {
                image = preview
            }
        }
        // 원본은 GIF를 보고 있거나 사진을 확대했을 때만 받아 데이터를 아낍니다.
        .task(id: isCurrent && (isGIF || needsOriginal)) {
            guard isCurrent, isGIF || needsOriginal, !hasOriginal,
                  let data = await viewModel.originalImageData(for: item), !Task.isCancelled
            else {
                return
            }
            if let original = await Self.decode(data), !Task.isCancelled {
                image = original
                hasOriginal = true
            }
            if isGIF {
                animation = AnimatedImageSource(data: data)
            }
        }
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

/// 사진 정보 시트입니다. EXIF 값은 어댑터가 연결되면 채워지는 자리입니다.
struct PhotoInfoSheet: View {
    let item: VaultBrowserItem

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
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
                Section {
                    LabeledContent("촬영 일시", value: "연결 후 표시")
                    LabeledContent("카메라", value: "연결 후 표시")
                    LabeledContent("해상도", value: "연결 후 표시")
                    LabeledContent("촬영 위치", value: "연결 후 표시")
                } header: {
                    Text("EXIF")
                } footer: {
                    Text("EXIF 정보는 사진 원본을 복호화해 읽으면 여기에 표시돼요.")
                }
            }
            .navigationTitle("사진 정보")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("완료") { dismiss() }
                            .accessibilityLabel("사진 정보 닫기")
                    }
                }
        }
    }
}
