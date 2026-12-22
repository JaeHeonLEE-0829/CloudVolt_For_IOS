import AVFoundation
import SwiftUI
import UIKit
import VaultCore

/// 동영상 화면입니다. 시스템 플레이어(AVPlayer)로 스트리밍하고,
/// 재생 조절 막대는 VLC 동영상처럼 뷰어가 직접 그려 위쪽 막대와 함께 숨고 나옵니다.
///
/// 재생 엔진(`MediaViewModel.streamPlayer`)과 영상 표면·PiP(`VideoPlaybackHost`)은 뷰어와
/// 작은 화면이 함께 쓰는 하나뿐인 것입니다. 이 화면은 자기 자리에 표면을 얹기만 하므로
/// 작은 화면으로 내리거나 다시 키워도 `AVPlayer`를 새로 만들지 않습니다.
struct VideoPlayerView: View {
    @Bindable var viewModel: MediaViewModel
    /// 이 화면이 보여 주는 항목 ID입니다. 뷰가 다른 항목으로 재사용되면 이전 항목의 PiP·플레이어를 끊습니다.
    var itemID: String?
    /// 시스템 플레이어가 영상을 그리지 못하는 동영상을 대체 재생기로 넘길 수 있는지 여부입니다.
    var allowsFallback: Bool = true
    /// 루트 화면이 만들어 넣은 공유 표면 호스트입니다. 없으면(미리보기·화면 시험) 이 화면이 하나 만듭니다.
    @Environment(\.videoPlaybackHost) private var sharedHost: VideoPlaybackHost?
    @State private var soloHost = VideoPlaybackHost()

    private var streamPlayer: MediaStreamPlayer {
        viewModel.streamPlayer
    }

    private var host: VideoPlaybackHost {
        sharedHost ?? soloHost
    }

    private var pictureInPicture: VideoPictureInPicture {
        host.pictureInPicture
    }

    var body: some View {
        Group {
            if let player = streamPlayer.player {
                ZStack {
                    SystemVideoPlayer(
                        host: host,
                        player: player,
                        fills: viewModel.preferences.scaleMode == .fill,
                        isChromeHidden: viewModel.hidesChrome,
                        recoveryCount: viewModel.recoveryCount,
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
        .overlay(alignment: .top) {
            recoveryNoticeOverlay
        }
        .mediaStreamPlayback(
            viewModel: viewModel,
            streamPlayer: streamPlayer,
            allowsFallback: allowsFallback
        )
        .onAppear {
            host.bind(viewModel: viewModel)
        }
        .onChange(of: viewModel.preferences.pipSafeMode) { _, safeMode in
            // 안전 모드로 바꾸면 자동 PiP를 바로 끄거나 켭니다.
            pictureInPicture.setAutomaticStartAllowed(!safeMode)
        }
        .onChange(of: viewModel.currentItem?.id) { _, newID in
            // 뷰가 다른 항목으로 재사용되면 이전 항목의 PiP 세션을 끊습니다.
            // 플레이어 정리는 새 세대를 보고 `MediaViewModel.resetPlaybackState()`와
            // `mediaStreamPlayback` 작업이 맡습니다.
            if let itemID, newID != itemID {
                pictureInPicture.resetForRebind()
            }
        }
        .onChange(of: viewModel.recoveryCount) { _, _ in
            // 플랜 B(재생 문제 복구): 떠 있던 PiP 세션을 끊고 새 세대로 다시 묶습니다.
            pictureInPicture.resetForRebind()
        }
    }

    /// 복구가 일어났을 때 잠깐 보여 주는 안내입니다.
    @ViewBuilder
    private var recoveryNoticeOverlay: some View {
        if let notice = viewModel.recoveryNotice {
            Text(notice)
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                .padding(.top, 64)
                .transition(.opacity)
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(2.5))
                    if !Task.isCancelled {
                        viewModel.dismissRecoveryNotice()
                    }
                }
        }
    }
}

/// 시스템 플레이어(AVPlayer) 동영상 화면입니다.
///
/// 영상은 공유 표면 호스트(`VideoPlaybackHost`)의 하나뿐인 `AVPlayerLayer` 뷰로 그리고,
/// 이 화면은 자기 자리(컨테이너)에 그 뷰를 옮겨 담습니다. 화면 속 화면(PiP)은 그 레이어에
/// 한 번만 연결한 `AVPictureInPictureController`가 맡습니다. 재생 조절 단추와 막대는
/// `VideoPlayerControls`가 그려, 위쪽 막대(`ViewerTopBar`)와 겹치는 시스템 상단 컨트롤이 없습니다.
private struct SystemVideoPlayer: UIViewRepresentable {
    /// 표면·플레이어 연결·PiP·배경 전환을 맡는 공유 호스트입니다.
    let host: VideoPlaybackHost
    let player: AVPlayer
    /// 빈 곳이 없게 화면을 채울지 여부입니다.
    let fills: Bool
    /// 위쪽 막대가 숨겨져 있는지 여부입니다. 숨겨져 있으면 화면 위쪽 절반의 아래 쓸기를
    /// 동영상 닫기가 아니라 위쪽 막대 꺼내기로 넘깁니다.
    let isChromeHidden: Bool
    /// 플레이어를 다시 묶은 횟수입니다. 이 값이 바뀌면 레이어와 PiP 연결을 다시 맞춥니다(플랜 B).
    let recoveryCount: Int
    /// 영상을 한 번 누르면 불립니다. 조절 막대와 위쪽 막대를 숨기거나 보여 줍니다.
    let onTap: () -> Void
    /// 아래로 쓸면 불립니다.
    let onClose: () -> Void

    @MainActor
    final class Coordinator {
        let host: VideoPlaybackHost

        init(host: VideoPlaybackHost) {
            self.host = host
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(host: host)
    }

    func makeUIView(context _: Context) -> VideoSurfaceContainerView {
        let view = VideoSurfaceContainerView()
        view.backgroundColor = .black
        host.claimSurface(
            container: view,
            player: player,
            fills: fills,
            isChromeHidden: isChromeHidden,
            recoveryCount: recoveryCount,
            onTap: onTap,
            onClose: onClose
        )
        return view
    }

    static func dismantleUIView(_ view: VideoSurfaceContainerView, coordinator: Coordinator) {
        // 화면이 사라져도 플레이어는 정리하지 않습니다. 작은 화면으로 자리만 옮기는 중이면
        // 표면과 PiP를 그대로 두고, 플레이어가 이미 정리됐을 때만 호스트가 표면을 놓습니다.
        coordinator.host.releaseSurface(container: view)
    }

    func updateUIView(_ view: VideoSurfaceContainerView, context _: Context) {
        host.updateSurface(
            container: view,
            player: player,
            fills: fills,
            isChromeHidden: isChromeHidden,
            recoveryCount: recoveryCount,
            onTap: onTap,
            onClose: onClose
        )
    }
}

/// 공유 영상 표면(`VideoPlayerLayerView`)을 담는 화면의 자리입니다.
///
/// 회전하거나 작은 화면↔뷰어로 크기가 바뀌어도 표면이 빈틈없이 자리를 채우도록
/// 레이아웃 때마다 표면의 프레임을 맞춥니다.
final class VideoSurfaceContainerView: UIView {
    weak var surface: UIView? {
        didSet {
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface?.frame = bounds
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

    /// 영상 레이어에 플레이어를 붙이거나 다시 붙입니다.
    ///
    /// 배경에서 떼어 두었던 레이어를 앞으로 돌아왔을 때 다시 연결해 검은 화면이 남지 않게 합니다.
    func attachPlayer(_ player: AVPlayer, fills: Bool) {
        if playerLayer.player !== player {
            playerLayer.player = player
        }
        let gravity: AVLayerVideoGravity = fills ? .resizeAspectFill : .resizeAspect
        if playerLayer.videoGravity != gravity {
            playerLayer.videoGravity = gravity
        }
        setNeedsLayout()
        playerLayer.setNeedsLayout()
    }
}
