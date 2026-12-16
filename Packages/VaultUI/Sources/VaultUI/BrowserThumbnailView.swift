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

    #if canImport(UIKit)
        /// 화면을 다시 그릴 때마다 풀지 않도록, 압축을 푼 이미지를 들고 있습니다.
        @State private var image: UIImage?
    #endif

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
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: item.id) {
            #if canImport(UIKit)
                let data = await viewModel.thumbnailData(
                    for: item,
                    renditionPixelSize: renditionPixelSize
                )
                guard !Task.isCancelled else {
                    return
                }
                image = await data.flatMap(UIImage.init(data:))?.byPreparingForDisplay()
            #endif
        }
    }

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
            .background(item.kind.tintColor.opacity(0.15))
    }
}
