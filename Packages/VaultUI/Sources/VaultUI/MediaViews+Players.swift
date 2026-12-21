import AVKit
import SwiftUI
import UIKit
import VaultCore

/// 동영상 화면입니다. 시스템 플레이어를 그대로 써서 재생 막대, 속도, 자막,
/// AirPlay, 화면 속 화면(PiP)을 사진 앱과 같은 방식으로 다룹니다.
struct VideoPlayerView: View {
    @Bindable var viewModel: MediaViewModel
    /// 시스템 플레이어가 영상을 그리지 못하는 동영상을 대체 재생기로 넘길 수 있는지 여부입니다.
    var allowsFallback: Bool = true
    @State private var streamPlayer = MediaStreamPlayer()

    var body: some View {
        Group {
            if let player = streamPlayer.player {
                SystemVideoPlayer(
                    player: player,
                    fills: viewModel.preferences.scaleMode == .fill,
                    showsControls: !viewModel.isMiniPlayer,
                    isChromeHidden: viewModel.hidesChrome,
                    onTap: {
                        if viewModel.isMiniPlayer {
                            viewModel.expand()
                        } else {
                            withAnimation { viewModel.hidesChrome.toggle() }
                        }
                    },
                    onClose: { viewModel.minimize() }
                )
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mediaStreamPlayback(
            viewModel: viewModel,
            streamPlayer: streamPlayer,
            allowsFallback: allowsFallback
        )
    }
}

private struct SystemVideoPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    /// 빈 곳이 없게 화면을 채울지 여부입니다.
    let fills: Bool
    /// 작은 화면에서는 시스템 재생 단추를 감춥니다.
    let showsControls: Bool
    /// 위쪽 막대가 숨겨져 있는지 여부입니다. 숨겨져 있으면 화면 위쪽 절반의 아래 쓸기를
    /// 동영상 닫기가 아니라 위쪽 막대 꺼내기로 넘깁니다.
    let isChromeHidden: Bool
    /// 영상을 한 번 누르면 불립니다. 시스템 재생 단추와 함께 위쪽 막대를 숨기거나 보여 줍니다.
    let onTap: () -> Void
    /// 아래로 쓸면 불립니다.
    let onClose: () -> Void

    @MainActor
    final class Coordinator {
        let gestures = PlayerGestures()
        var fills: Bool?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.player = player
        context.coordinator.gestures.attach(to: controller.view, holdAndPinch: false)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player {
            controller.player = player
        }
        if controller.showsPlaybackControls != showsControls {
            controller.showsPlaybackControls = showsControls
        }
        context.coordinator.gestures.onTap = onTap
        context.coordinator.gestures.onClose = onClose
        context.coordinator.gestures.isChromeHidden = isChromeHidden
        // 손가락으로 벌려 바꾼 크기를 덮어쓰지 않도록 설정이 바뀔 때만 넣습니다.
        if context.coordinator.fills != fills {
            context.coordinator.fills = fills
            controller.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        }
    }
}
