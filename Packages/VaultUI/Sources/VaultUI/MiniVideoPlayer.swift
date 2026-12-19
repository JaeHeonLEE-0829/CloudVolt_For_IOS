import SwiftUI
import VaultCore

/// 뷰어를 내린 뒤에도 동영상을 이어 보는 작은 화면입니다. 누르면 다시 커지고, X를 눌러야 꺼집니다.
///
/// 뷰어와 같은 플레이어 뷰를 새로 만들어 뷰 모델의 재생 위치에서 이어 재생합니다.
/// shortcut: 자리는 오른쪽 아래로 고정입니다. 끌어서 옮기려면 위치 상태와 끌기 제스처를 더하세요.
struct MiniVideoPlayer: View {
    let viewModel: MediaViewModel

    @Environment(\.fallbackVideoPlayer) private var fallbackVideoPlayer
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        if viewModel.isMiniPlayer, let item = viewModel.currentItem, item.kind == .video {
            let width: CGFloat = horizontalSizeClass == .regular ? 360 : 240
            ZStack(alignment: .top) {
                Color.black
                if fallbackVideoPlayer.supports(item) || !viewModel.externalSubtitles(for: item).isEmpty {
                    fallbackVideoPlayer.content(viewModel)
                } else {
                    VideoPlayerView(viewModel: viewModel)
                }
                HStack {
                    button("끄기", systemImage: "xmark") { viewModel.close() }
                    Spacer()
                    button(viewModel.isPlaying ? "일시정지" : "재생", systemImage: viewModel.isPlaying ? "pause.fill" : "play.fill") {
                        viewModel.togglePlay()
                    }
                    button("크게 보기", systemImage: "arrow.up.left.and.arrow.down.right") { viewModel.expand() }
                }
            }
            .frame(width: width, height: width * 9 / 16)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(radius: 8)
            .task(id: item.id) {
                // 다음 동영상으로 넘어가면 주소가 비어 있어, 뷰어 대신 여기서 불러옵니다.
                if viewModel.currentStreamURL == nil {
                    await viewModel.loadCurrentContent()
                }
            }
            .transition(.scale(scale: 0.8).combined(with: .opacity))
        }
    }

    private func button(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.45), in: Circle().inset(by: 6))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }
}
