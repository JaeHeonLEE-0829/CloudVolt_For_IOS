import SwiftUI
import VaultCore
#if canImport(UIKit)
    import UIKit
#endif

/// 사진 갤러리입니다. 페이지 스와이프로 넘기고, 핀치와 더블탭으로 확대합니다.
struct PhotoGalleryView: View {
    @Bindable var viewModel: MediaViewModel
    @State private var showsInfo = false

    private var photos: [VaultBrowserItem] {
        viewModel.items.filter { $0.kind == .image }
    }

    var body: some View {
        TabView(selection: selection) {
            ForEach(photos) { photo in
                ZoomablePhotoView(viewModel: viewModel, item: photo)
                    .tag(photo.id)
            }
        }
        #if os(iOS)
        .tabViewStyle(.page(indexDisplayMode: .automatic))
        #endif
        .background(Color.black)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsInfo = true
                } label: {
                    Label("정보", systemImage: "info.circle")
                }
                .accessibilityLabel("사진 정보")
            }
        }
        .sheet(isPresented: $showsInfo) {
            if let item = viewModel.currentItem {
                PhotoInfoSheet(item: item)
                    .presentationDetents([.medium, .large])
            }
        }
        .accessibilityLabel("사진 갤러리")
        .accessibilityHint("좌우로 쓸어 넘겨 다른 사진을 볼 수 있어요.")
    }

    private var selection: Binding<String> {
        Binding(
            get: { viewModel.gallery.currentID ?? photos.first?.id ?? "" },
            set: { viewModel.goTo(itemID: $0) }
        )
    }
}

/// 핀치 줌과 더블탭 줌 토글을 지원하는 사진 한 장입니다.
struct ZoomablePhotoView: View {
    @Bindable var viewModel: MediaViewModel
    let item: VaultBrowserItem

    @State private var scale: CGFloat = 1
    @State private var gestureScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var gestureOffset: CGSize = .zero
    #if canImport(UIKit)
        /// 확대·이동 중에 매번 풀지 않도록, 압축을 푼 이미지를 들고 있습니다.
        @State private var image: UIImage?
    #endif

    var body: some View {
        GeometryReader { proxy in
            photoContent
                .frame(width: proxy.size.width, height: proxy.size.height)
                .scaleEffect(scale * gestureScale)
                .offset(
                    x: offset.width + gestureOffset.width,
                    y: offset.height + gestureOffset.height
                )
                .gesture(magnifyGesture)
                .simultaneousGesture(dragGesture)
                .onTapGesture(count: 2) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        if scale > 1 {
                            scale = 1
                            offset = .zero
                        } else {
                            scale = 2.5
                        }
                    }
                }
                .accessibilityLabel(item.name)
                .accessibilityHint("두 번 탭하면 확대하거나 원래 크기로 돌아가요.")
                .accessibilityAction(named: "확대 토글") {
                    scale = scale > 1 ? 1 : 2.5
                    if scale == 1 {
                        offset = .zero
                    }
                }
        }
        .clipped()
        .task(id: item.id) {
            #if canImport(UIKit)
                let data = await viewModel.thumbnailData(for: item)
                guard !Task.isCancelled else {
                    return
                }
                image = await data.flatMap(UIImage.init(data:))?.byPreparingForDisplay()
            #endif
        }
        .onChange(of: viewModel.gallery.currentID) { _, _ in
            scale = 1
            gestureScale = 1
            offset = .zero
            gestureOffset = .zero
        }
    }

    @ViewBuilder
    private var photoContent: some View {
        #if canImport(UIKit)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                photoPlaceholder
            }
        #else
            photoPlaceholder
        #endif
    }

    private var photoPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo")
                .font(.system(size: 64))
                .foregroundStyle(.white.opacity(0.7))
                .accessibilityHidden(true)
            Text(item.name)
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Text("미리보기를 불러오면 여기에 사진이 표시돼요.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                gestureScale = value.magnification
            }
            .onEnded { value in
                scale = min(5, max(1, scale * value.magnification))
                gestureScale = 1
                if scale == 1 {
                    offset = .zero
                }
            }
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                // 확대 중일 때만 끌어 옮기고, 평소에는 페이지 스와이프에 맡깁니다.
                guard scale > 1 else {
                    return
                }
                gestureOffset = value.translation
            }
            .onEnded { value in
                guard scale > 1 else {
                    return
                }
                offset = CGSize(
                    width: offset.width + value.translation.width,
                    height: offset.height + value.translation.height
                )
                gestureOffset = .zero
            }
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
