import SwiftUI
import VaultCore
#if canImport(AVKit)
    import AVFoundation
    import AVKit
#endif
#if canImport(UIKit)
    import UIKit
#endif

/// 동영상 플레이어입니다. 스트리밍 URL이 있으면 `AVKit`으로 재생하고,
/// 없으면(목) 자리 표시 화면과 같은 컨트롤로 상태 전이만 보여줍니다.
///
/// 실제 복호화 스트리밍 URL은 `MediaActions.streamURL` 경계로 받습니다.
/// `VaultUI`는 `VaultMedia`에 의존하지 않습니다.
struct VideoPlayerView: View {
    @Bindable var viewModel: MediaViewModel

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #if canImport(AVKit)
        @State private var player: AVPlayer?
    #endif

    var body: some View {
        VStack(spacing: 16) {
            videoSurface
                .frame(maxWidth: horizontalSizeClass == .regular ? 960 : .infinity)
                .aspectRatio(16 / 9, contentMode: .fit)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 12))
                .clipShape(RoundedRectangle(cornerRadius: 12))

            if let item = viewModel.currentItem {
                Text(item.name)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .accessibilityLabel("동영상 \(item.name)")
            }

            MediaPlaybackControls(viewModel: viewModel, showsTrackMenus: true)
                .frame(maxWidth: horizontalSizeClass == .regular ? 720 : .infinity)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #if canImport(AVKit)
            .task(id: viewModel.currentStreamURL) {
                await preparePlayer()
            }
            .onChange(of: viewModel.isPlaying) { _, isPlaying in
                if isPlaying {
                    player?.play()
                    player?.rate = Float(viewModel.preferences.rate)
                } else {
                    player?.pause()
                }
            }
            .onChange(of: viewModel.preferences.rate) { _, rate in
                if viewModel.isPlaying {
                    player?.rate = Float(rate)
                }
            }
            .onChange(of: viewModel.seekCount) { _, _ in
                player?.seek(
                    to: CMTime(seconds: viewModel.position, preferredTimescale: 600)
                )
            }
            .onDisappear {
                player?.pause()
            }
        #endif
    }

    @ViewBuilder
    private var videoSurface: some View {
        #if canImport(AVKit)
            if let player {
                VideoPlayer(player: player)
                    .accessibilityLabel("동영상 재생 화면")
            } else {
                mockSurface
            }
        #else
            mockSurface
        #endif
    }

    private var mockSurface: some View {
        VStack(spacing: 12) {
            Image(systemName: viewModel.isPlaying ? "pause.circle" : "play.circle")
                .font(.system(size: 64))
                .foregroundStyle(.white.opacity(0.85))
                .accessibilityHidden(true)
            Text(
                viewModel.currentStreamURL == nil
                    ? "스트리밍이 연결되면 여기에 동영상이 재생돼요."
                    : "동영상을 준비하고 있어요."
            )
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.7))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("동영상 미리보기 자리")
    }

    #if canImport(AVKit)
        /// 스트리밍 URL로 플레이어를 만들고 길이와 이어보기 위치를 맞춥니다.
        private func preparePlayer() async {
            player?.pause()
            player = nil
            guard let url = viewModel.currentStreamURL else {
                return
            }
            let newPlayer = AVPlayer(url: url)
            player = newPlayer
            if let duration = try? await newPlayer.currentItem?.asset.load(.duration), duration.isNumeric {
                viewModel.duration = duration.seconds
            }
            if viewModel.position > 0 {
                await newPlayer.seek(
                    to: CMTime(seconds: viewModel.position, preferredTimescale: 600)
                )
            }
            if viewModel.isPlaying {
                newPlayer.play()
                newPlayer.rate = Float(viewModel.preferences.rate)
            }
        }
    #endif
}

/// 오디오 플레이어입니다. 아트워크 자리와 재생 컨트롤을 보여줍니다.
struct AudioPlayerView: View {
    @Bindable var viewModel: MediaViewModel

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @State private var artworkData: Data?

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
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: viewModel.currentItem?.id) {
            artworkData = nil
            if let item = viewModel.currentItem {
                artworkData = await viewModel.thumbnailData(for: item, renditionPixelSize: ThumbnailRenditionSize.primary.pixelSize)
            }
        }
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
