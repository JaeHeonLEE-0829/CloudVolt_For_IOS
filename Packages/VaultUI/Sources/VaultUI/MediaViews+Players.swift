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
                SystemVideoPlayer(player: player, fills: viewModel.preferences.scaleMode == .fill) {
                    withAnimation { viewModel.hidesChrome.toggle() }
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mediaStreamPlayback(viewModel: viewModel, streamPlayer: streamPlayer)
    }
}

private struct SystemVideoPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    /// 빈 곳이 없게 화면을 채울지 여부입니다.
    let fills: Bool
    /// 영상을 한 번 누르면 불립니다. 시스템 재생 단추와 함께 위쪽 막대를 숨기거나 보여 줍니다.
    let onTap: () -> Void

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTap: () -> Void = {}
        var fills: Bool?

        @objc func didTap() {
            onTap()
        }

        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
        ) -> Bool {
            true
        }

        /// 재생 단추나 막대를 누른 것은 화면을 누른 것으로 치지 않습니다.
        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UIControl {
                    return false
                }
                view = current.superview
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.player = player
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.didTap))
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        controller.view.addGestureRecognizer(tap)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player {
            controller.player = player
        }
        context.coordinator.onTap = onTap
        // 손가락으로 벌려 바꾼 크기를 덮어쓰지 않도록 설정이 바뀔 때만 넣습니다.
        if context.coordinator.fills != fills {
            context.coordinator.fills = fills
            controller.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        }
    }
}
