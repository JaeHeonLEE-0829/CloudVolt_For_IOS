import AVKit
import SwiftUI
import UIKit
import VaultCore

/// 동영상 화면입니다. 시스템 플레이어를 그대로 써서 재생 막대, 속도, 자막,
/// AirPlay, 화면 속 화면(PiP)을 사진 앱과 같은 방식으로 다룹니다.
///
/// 플레이어와 시스템 화면은 뷰 모델에 하나만 있고, 뷰어와 작은 화면은 자기 차례일 때 품기만 합니다.
struct VideoPlayerView: View {
    let viewModel: MediaViewModel
    /// 시스템 플레이어가 영상을 그리지 못하는 동영상을 대체 재생기로 넘길 수 있는지 여부입니다.
    var allowsFallback = true
    /// 작은 화면이 쓰는 뷰인지 여부입니다.
    var isMini = false

    var body: some View {
        Group {
            if viewModel.streamPlayer.player != nil {
                SystemVideoPlayer(
                    controller: viewModel.streamPlayer.controller,
                    isOwner: viewModel.isMiniPlayer == isMini,
                    isMini: isMini,
                    fills: viewModel.preferences.scaleMode == .fill,
                    isChromeHidden: viewModel.hidesChrome,
                    onTap: { withAnimation { viewModel.hidesChrome.toggle() } },
                    onClose: { viewModel.minimize() }
                )
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mediaStreamPlayback(viewModel: viewModel, allowsFallback: allowsFallback)
    }
}

private struct SystemVideoPlayer: UIViewControllerRepresentable {
    let controller: AVPlayerViewController
    /// 지금 이 화면이 플레이어를 품을 차례인지 여부입니다. 닫히는 쪽이 도로 가져가지 않게 합니다.
    let isOwner: Bool
    let isMini: Bool
    /// 빈 곳이 없게 화면을 채울지 여부입니다.
    let fills: Bool
    /// 위쪽 막대가 숨겨져 있는지 여부입니다. 숨겨져 있으면 화면 위쪽 절반의 아래 쓸기를
    /// 동영상 닫기가 아니라 위쪽 막대 꺼내기로 넘깁니다.
    let isChromeHidden: Bool
    /// 영상을 한 번 누르면 불립니다. 시스템 재생 단추와 함께 위쪽 막대를 숨기거나 보여 줍니다.
    let onTap: () -> Void
    /// 아래로 쓸면 불립니다.
    let onClose: () -> Void

    /// 직접 그린 위쪽 막대(`ViewerTopBar`)의 높이입니다. 시스템 단추를 이만큼 내려 겹치지 않게 합니다.
    private static let topBarHeight: CGFloat = 60

    @MainActor
    final class Coordinator {
        let gestures = PlayerGestures()
        var fills: Bool?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> VideoContainerController {
        let container = VideoContainerController()
        if !isMini {
            context.coordinator.gestures.attach(to: container.view, holdAndPinch: false)
        }
        return container
    }

    func updateUIViewController(_ container: VideoContainerController, context: Context) {
        context.coordinator.gestures.onTap = onTap
        context.coordinator.gestures.onClose = onClose
        context.coordinator.gestures.isChromeHidden = isChromeHidden
        guard isOwner else {
            return
        }
        if controller.parent !== container {
            container.adopt(controller)
            // 작은 화면에서는 시스템 재생 단추를 감춥니다.
            controller.showsPlaybackControls = !isMini
            controller.additionalSafeAreaInsets.top = isMini ? 0 : Self.topBarHeight
        }
        // 손가락으로 벌려 바꾼 크기를 덮어쓰지 않도록 설정이 바뀔 때만 넣습니다.
        if context.coordinator.fills != fills {
            context.coordinator.fills = fills
            controller.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        }
    }

    static func dismantleUIViewController(_ container: VideoContainerController, coordinator _: Coordinator) {
        container.releasePlayer()
    }
}

/// 하나뿐인 시스템 플레이어 화면을 잠시 품는 자리입니다.
///
/// SwiftUI가 닫히는 화면을 정리할 때 다른 화면으로 옮겨 간 플레이어까지 떼어 내지 않도록 한 겹 둡니다.
final class VideoContainerController: UIViewController {
    func adopt(_ player: AVPlayerViewController) {
        let rate = player.player?.rate ?? 0
        Self.detach(player)
        addChild(player)
        player.view.frame = view.bounds
        player.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(player.view)
        player.didMove(toParent: self)
        // 화면을 옮기는 순간 시스템이 멈췄으면 하던 재생을 이어 갑니다.
        if rate != 0, player.player?.rate == 0 {
            player.player?.rate = rate
        }
    }

    /// 아직 이 자리에 있을 때만 떼어 냅니다.
    func releasePlayer() {
        for child in children {
            Self.detach(child)
        }
    }

    private static func detach(_ child: UIViewController) {
        guard child.parent != nil else {
            return
        }
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
    }
}
