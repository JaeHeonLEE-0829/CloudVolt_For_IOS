import SwiftUI
import VaultCore
#if canImport(UIKit)
    import UIKit
#endif

/// 썸네일 데이터를 이미지로 보여줍니다. 데이터가 없으면 종류
/// 아이콘으로 폴백합니다. 폴더 타일과 호버 미리보기가 공유합니다.
struct BrowserThumbnailView: View {
    @Bindable var viewModel: BrowserViewModel
    let item: VaultBrowserItem
    let size: Double
    var renditionPixelSize: Int = 256
    /// 정하지 않으면 크기에 맞춥니다.
    var cornerRadius: Double?

    #if canImport(UIKit)
        /// 화면을 다시 그릴 때마다 풀지 않도록, 압축을 푼 이미지를 들고 있습니다.
        @State private var image: UIImage?
    #endif
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            content
            if item.kind == .video {
                Image(systemName: "play.circle.fill")
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .padding(2)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius ?? BrowserItemIcon.cornerRadius(size)))
        .task(id: item.id) {
            #if canImport(UIKit)
                await load(renditionPixelSize)
                // 큰 칸에서는 저장된 작은 썸네일을 먼저 보여 주고 선명한 것으로 바꿉니다.
                // 1.5배쯤 늘려도 흐려 보이지 않으므로, 뷰어와 같은 큰 그림은 한 줄에 하나일 때만 씁니다.
                let sharp = ThumbnailRenditionSize.fitting(targetPixelSize: Int(size * displayScale * 0.65)).pixelSize
                if image != nil, sharp > renditionPixelSize {
                    await load(sharp)
                }
            #endif
        }
    }

    #if canImport(UIKit)
        private func load(_ pixelSize: Int) async {
            let data = await viewModel.thumbnailData(for: item, renditionPixelSize: pixelSize)
            let loaded = await data.flatMap(UIImage.init(data:))?.byPreparingForDisplay()
            if !Task.isCancelled, let loaded {
                image = loaded
            }
        }
    #endif

    @ViewBuilder
    private var content: some View {
        #if canImport(UIKit)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                placeholder
            }
        #else
            placeholder
        #endif
    }

    private var placeholder: some View {
        Image(systemName: item.kind.systemImage)
            .font(.system(size: size * 0.45))
            .foregroundStyle(item.kind.tintColor)
            .frame(width: size, height: size)
            .background(CloudVaultDesignTokens.raisedSurface)
    }
}
