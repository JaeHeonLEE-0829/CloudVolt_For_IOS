import SwiftUI
import VaultCore

/// 뷰어를 내린 뒤에도 동영상을 이어 보는 작은 화면입니다. 누르면 다시 커지고, X를 눌러야 꺼집니다.
///
/// 시스템 플레이어는 뷰어가 쓰던 것을 그대로 옮겨 받아 끊기지 않습니다. VLC 영상은 재생 위치에서 새로 엽니다.
/// 끌어서 놓으면 가까운 네 귀퉁이 중 하나에 붙습니다.
struct MiniVideoPlayer: View {
    let viewModel: MediaViewModel
    /// 탭 막대를 가리지 않도록 아래에 띄울 높이입니다.
    let bottomInset: CGFloat

    @State private var corner = Alignment.bottomTrailing
    @State private var drag = CGSize.zero
    @Environment(\.fallbackVideoPlayer) private var fallbackVideoPlayer
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        GeometryReader { proxy in
            if viewModel.isMiniPlayer, let item = viewModel.currentItem, item.kind == .video {
                player(item, container: proxy.frame(in: .global))
                    .offset(drag)
                    .padding(EdgeInsets(top: 56, leading: 16, bottom: bottomInset, trailing: 16))
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: corner)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: corner)
    }

    private func player(_ item: VaultBrowserItem, container: CGRect) -> some View {
        let width: CGFloat = horizontalSizeClass == .regular ? 360 : 240
        return ZStack(alignment: .top) {
            Color.black
            if fallbackVideoPlayer.handles(item, viewModel: viewModel) {
                fallbackVideoPlayer.content(viewModel)
            } else {
                VideoPlayerView(viewModel: viewModel, allowsFallback: fallbackVideoPlayer.isAvailable, isMini: true)
            }
            if viewModel.isWaitingForContent {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("불러오는 중")
            }
            // 플레이어 대신 손길을 받아, 누르면 키우고 끌면 옮깁니다.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { viewModel.expand() }
                .gesture(
                    DragGesture(minimumDistance: 10, coordinateSpace: .global)
                        .onChanged { drag = $0.translation }
                        .onEnded { value in
                            corner = Alignment(
                                horizontal: value.location.x < container.midX ? .leading : .trailing,
                                vertical: value.location.y < container.midY ? .top : .bottom
                            )
                            drag = .zero
                        }
                )
                .accessibilityHidden(true)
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

extension View {
    /// 누른 썸네일에서 커지며 열리는 전환입니다. 동영상으로 연 뷰어에는 붙이지 않습니다:
    /// 전환이 다는 쓸어 닫기 인식기가 플레이어의 쓸어내리기(작은 화면으로 내리기)를 막습니다.
    @ViewBuilder
    func viewerZoom(for viewModel: MediaViewModel, in namespace: Namespace.ID) -> some View {
        if viewModel.opensOnVideo {
            self
        } else {
            navigationTransition(.zoom(sourceID: viewModel.currentItem?.id ?? "", in: namespace))
        }
    }
}
