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
