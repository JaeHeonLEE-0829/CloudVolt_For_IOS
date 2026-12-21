import AVFoundation
import SwiftUI
import UIKit
import VaultCore

/// 동영상 화면입니다. 시스템 플레이어(AVPlayer)로 스트리밍하고,
/// 재생 조절 막대는 VLC 동영상처럼 뷰어가 직접 그려 위쪽 막대와 함께 숨고 나옵니다.
struct VideoPlayerView: View {
    @Bindable var viewModel: MediaViewModel
    /// 시스템 플레이어가 영상을 그리지 못하는 동영상을 대체 재생기로 넘길 수 있는지 여부입니다.
    var allowsFallback: Bool = true
    @State private var streamPlayer = MediaStreamPlayer()
    @State private var pictureInPicture = VideoPictureInPicture()

    var body: some View {
        Group {
            if let player = streamPlayer.player {
                ZStack {
                    SystemVideoPlayer(
                        player: player,
                        fills: viewModel.preferences.scaleMode == .fill,
                        isChromeHidden: viewModel.hidesChrome,
                        pictureInPicture: pictureInPicture,
                        onTap: {
                            if viewModel.isMiniPlayer {
                                viewModel.expand()
                            } else {
                                withAnimation { viewModel.hidesChrome.toggle() }
                            }
                        },
                        onClose: { viewModel.minimize() }
                    )
                    // 시스템 플레이어의 기본 컨트롤은 뷰어 위쪽 막대와 같은 자리에 단추를 그려
                    // 겹쳤습니다. 그래서 기본 컨트롤을 끄고, 위쪽 막대와 함께 숨고 나오는
                    // 조절 막대를 직접 그립니다. 작은 화면에는 작은 화면 단추가 따로 있습니다.
                    if !viewModel.isMiniPlayer, !viewModel.hidesChrome {
                        VideoPlayerControls(
                            viewModel: viewModel,
                            streamPlayer: streamPlayer,
                            pictureInPicture: pictureInPicture
                        )
                        .transition(.opacity)
                    }
                }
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
        .onAppear {
            connectPictureInPicture()
        }
    }

    /// 화면 속 화면(PiP)이 시작·종료·복귀할 때 플레이어와 뷰어 상태를 맞춥니다.
    ///
    /// PiP 창의 재생·일시정지·건너뛰기 단추는 AVPlayer를 직접 움직이므로, 그 결과를
    /// 뷰어에 그대로 옮겨야 원래 화면으로 돌아왔을 때 시간과 재생 상태가 어긋나지 않습니다.
    private func connectPictureInPicture() {
        pictureInPicture.onStart = { [streamPlayer] in
            streamPlayer.observesExternalPlayback = true
        }
        pictureInPicture.onWillStop = { [viewModel, streamPlayer] in
            streamPlayer.syncFromPlayer(viewModel: viewModel)
        }
        pictureInPicture.onStop = { [viewModel, streamPlayer] in
            streamPlayer.syncFromPlayer(viewModel: viewModel)
            streamPlayer.observesExternalPlayback = false
        }
        pictureInPicture.onRestore = { [viewModel, streamPlayer] in
            guard viewModel.isPlayable else {
                return false
            }
            // 작은 화면으로 내려 두었으면 뷰어를 다시 열어 원래 영상 자리로 돌려보냅니다.
            if viewModel.isMiniPlayer {
                viewModel.expand()
            }
            streamPlayer.syncFromPlayer(viewModel: viewModel)
            withAnimation { viewModel.hidesChrome = false }
            return true
        }
    }
}

/// 시스템 플레이어(AVPlayer) 동영상 화면입니다.
///
/// 영상은 `AVPlayerLayer`로 직접 그리고, 화면 속 화면(PiP)은 그 레이어에 연결한
/// `AVPictureInPictureController`가 맡습니다. 재생 조절 단추와 막대는 `VideoPlayerControls`가
/// 그려, 위쪽 막대(`ViewerTopBar`)와 겹치는 시스템 상단 컨트롤이 없습니다.
private struct SystemVideoPlayer: UIViewRepresentable {
    let player: AVPlayer
    /// 빈 곳이 없게 화면을 채울지 여부입니다.
    let fills: Bool
    /// 위쪽 막대가 숨겨져 있는지 여부입니다. 숨겨져 있으면 화면 위쪽 절반의 아래 쓸기를
    /// 동영상 닫기가 아니라 위쪽 막대 꺼내기로 넘깁니다.
    let isChromeHidden: Bool
    /// 영상 레이어에 연결하는 화면 속 화면 컨트롤러입니다.
    let pictureInPicture: VideoPictureInPicture
    /// 영상을 한 번 누르면 불립니다. 조절 막대와 위쪽 막대를 숨기거나 보여 줍니다.
    let onTap: () -> Void
    /// 아래로 쓸면 불립니다.
    let onClose: () -> Void

    @MainActor
    final class Coordinator {
        let gestures = PlayerGestures()
        var fills: Bool?
        var pictureInPicture: VideoPictureInPicture?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> VideoPlayerLayerView {
        let view = VideoPlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        context.coordinator.fills = fills
        context.coordinator.gestures.attach(to: view, holdAndPinch: false)
        context.coordinator.pictureInPicture = pictureInPicture
        pictureInPicture.attach(to: view.playerLayer, player: player)
        return view
    }

    static func dismantleUIView(_: VideoPlayerLayerView, coordinator: Coordinator) {
        // 뷰어가 닫히면 떠 있던 화면 속 화면 창도 정리합니다.
        coordinator.pictureInPicture?.stopIfActive()
    }

    func updateUIView(_ view: VideoPlayerLayerView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
            // 화질을 바꾸면 플레이어가 새로 만들어지므로 PiP 컨트롤러도 새 플레이어에 맞춥니다.
            pictureInPicture.attach(to: view.playerLayer, player: player)
        }
        context.coordinator.gestures.onTap = onTap
        context.coordinator.gestures.onClose = onClose
        context.coordinator.gestures.isChromeHidden = isChromeHidden
        // 손가락으로 바꾼 설정을 덮어쓰지 않도록 설정이 바뀔 때만 넣습니다.
        if context.coordinator.fills != fills {
            context.coordinator.fills = fills
            view.playerLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        }
    }
}

/// 영상을 `AVPlayerLayer`로 그리는 뷰입니다.
class VideoPlayerLayerView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    /// 이 뷰의 바탕 레이어인 영상 레이어입니다.
    var playerLayer: AVPlayerLayer {
        guard let layer = layer as? AVPlayerLayer else {
            fatalError("VideoPlayerLayerView의 레이어는 AVPlayerLayer여야 합니다.")
        }
        return layer
    }
}
