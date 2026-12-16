import AVKit
import SwiftUI
import UIKit
import VaultCore

/// 동영상 화면입니다. 시스템 플레이어를 그대로 써서 재생 막대, 속도, 자막,
/// AirPlay, 화면 속 화면(PiP)을 사진 앱과 같은 방식으로 다룹니다.
struct VideoPlayerView: View {
    @Bindable var viewModel: MediaViewModel
    @State private var streamPlayer = MediaStreamPlayer()

    var body: some View {
        Group {
            if let player = streamPlayer.player {
                SystemVideoPlayer(player: player)
            } else {
                Image(systemName: "film")
                    .font(.system(size: 64))
                    .foregroundStyle(.white.opacity(0.7))
                    .accessibilityLabel("동영상을 준비하고 있어요.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mediaStreamPlayback(viewModel: viewModel, streamPlayer: streamPlayer)
    }
}

private struct SystemVideoPlayer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context _: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context _: Context) {
        if controller.player !== player {
            controller.player = player
        }
    }
}

/// 오디오 플레이어입니다. 아트워크 자리와 재생 컨트롤을 보여줍니다.
/// 스트리밍 URL이 있으면 화면 없이 `AVPlayer`로 소리를 재생합니다.
struct AudioPlayerView: View {
    @Bindable var viewModel: MediaViewModel

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @State private var artworkData: Data?
    #if canImport(AVKit)
        @State private var streamPlayer = MediaStreamPlayer()
    #endif

    var body: some View {
        VStack(spacing: 20) {
            artwork
                .frame(
                    width: horizontalSizeClass == .regular ? 320 : 240,
                    height: horizontalSizeClass == .regular ? 320 : 240
                )
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(radius: 12, y: 4)

            if let item = viewModel.currentItem {
                VStack(spacing: 4) {
                    Text(item.name)
                        .font(.title3.bold())
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text("오디오 · \(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("오디오 \(item.name)")
            }

            MediaPlaybackControls(viewModel: viewModel, showsTrackMenus: true)
                .frame(maxWidth: horizontalSizeClass == .regular ? 560 : .infinity)
        }
        .task(id: viewModel.currentItem?.id) {
            artworkData = nil
            if let item = viewModel.currentItem {
                artworkData = await viewModel.thumbnailData(for: item, renditionPixelSize: ThumbnailRenditionSize.primary.pixelSize)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #if canImport(AVKit)
            .mediaStreamPlayback(viewModel: viewModel, streamPlayer: streamPlayer)
        #endif
    }

    @ViewBuilder
    private var artwork: some View {
        #if canImport(UIKit)
            if let artworkData, let image = UIImage(data: artworkData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .accessibilityLabel("앨범 아트워크")
            } else {
                artworkPlaceholder
            }
        #else
            artworkPlaceholder
        #endif
    }

    private var artworkPlaceholder: some View {
        ZStack {
            VaultFileKind.audio.tintColor.opacity(colorScheme == .dark ? 0.35 : 0.18)
            Image(systemName: "music.note")
                .font(.system(size: 88))
                .foregroundStyle(VaultFileKind.audio.tintColor)
                .accessibilityHidden(true)
        }
        .accessibilityLabel("아트워크 없음")
    }
}
