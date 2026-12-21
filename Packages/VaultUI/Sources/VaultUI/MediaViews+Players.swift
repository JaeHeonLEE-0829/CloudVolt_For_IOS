import AVFoundation
import Combine
import SwiftUI
import UIKit
import VaultCore

/// 동영상 화면입니다. 시스템 플레이어(AVPlayer)로 스트리밍하고,
/// 재생 조절 막대는 VLC 동영상처럼 뷰어가 직접 그려 위쪽 막대와 함께 숨고 나옵니다.
struct VideoPlayerView: View {
    @Bindable var viewModel: MediaViewModel
    /// 이 화면이 보여 주는 항목 ID입니다. 뷰가 다른 항목으로 재사용되면 이전 항목의 PiP·플레이어를 끊습니다.
    var itemID: String?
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
                        recoveryCount: viewModel.recoveryCount,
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
        .overlay(alignment: .top) {
            recoveryNoticeOverlay
        }
        .mediaStreamPlayback(
            viewModel: viewModel,
            streamPlayer: streamPlayer,
            allowsFallback: allowsFallback
        )
        .onAppear {
            connectPictureInPicture()
            pictureInPicture.setAutomaticStartAllowed(!viewModel.preferences.pipSafeMode)
        }
        .onChange(of: viewModel.preferences.pipSafeMode) { _, safeMode in
            // 안전 모드로 바꾸면 자동 PiP를 바로 끄거나 켭니다.
            pictureInPicture.setAutomaticStartAllowed(!safeMode)
        }
        .onChange(of: viewModel.currentItem?.id) { _, newID in
            // 뷰가 다른 항목으로 재사용되면 이전 항목의 PiP 세션을 끊습니다.
            // 플레이어 정리는 새 세대를 보고 mediaStreamPlayback 작업이 prepare에서 맡습니다.
            if let itemID, newID != itemID {
                pictureInPicture.resetForRebind()
            }
        }
        .onChange(of: viewModel.recoveryCount) { _, _ in
            // 플랜 B(재생 문제 복구): 떠 있던 PiP 세션을 끊고 새 세대로 다시 묶습니다.
            // 이전 플레이어 정리와 새 플레이어 생성은 세대가 바뀐 mediaStreamPlayback 작업이 맡습니다.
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

    /// 화면 속 화면(PiP)이 시작·종료·복귀할 때 플레이어와 뷰어 상태를 맞춥니다.
    ///
    /// PiP 창의 재생·일시정지·건너뛰기 단추는 AVPlayer를 직접 움직이므로, 그 결과를
    /// 뷰어에 그대로 옮겨야 원래 화면으로 돌아왔을 때 시간과 재생 상태가 어긋나지 않습니다.
    /// 모든 콜백은 `streamPlayer`가 지금 화면의 항목·세션 토큰에 묶여 있는지 확인해,
    /// 이전 항목의 PiP가 현재 항목이나 타임라인을 건드리지 못하게 합니다.
    private func connectPictureInPicture() {
        pictureInPicture.onStart = { [viewModel, streamPlayer] in
            streamPlayer.pictureInPictureDidStart(
                viewModel: viewModel,
                safeMode: viewModel.preferences.pipSafeMode
            )
        }
        pictureInPicture.onWillStop = { [viewModel, streamPlayer] in
            streamPlayer.syncFromPlayer(viewModel: viewModel, justRestored: true)
        }
        pictureInPicture.onStop = { [viewModel, streamPlayer] in
            // PiP가 끝나면 실제 위치·재생 여부를 한 번 맞춥니다. 이미 다른 항목으로 넘어갔으면
            // syncFromPlayer가 거절하고 이전 플레이어를 놓습니다.
            let synced = streamPlayer.syncFromPlayer(viewModel: viewModel, justRestored: true)
            if synced, viewModel.preferences.pipSafeMode {
                // 안전 모드: AVKit의 상태를 이어 쓰지 않고 깨끗한 플레이어로 다시 묶습니다.
                streamPlayer.teardown()
                viewModel.renewPlaybackSessionForSafeMode()
            }
            streamPlayer.observesExternalPlayback = false
        }
        pictureInPicture.onRestore = { [viewModel, streamPlayer] in
            // 지금 화면의 항목·세션에 묶인 PiP만 복귀를 받아들입니다. 이전 항목의 PiP가
            // 복귀를 요청하면 거절해 AVKit이 그 창을 정상적으로 닫게 합니다.
            guard viewModel.isPlayable, streamPlayer.isBound(to: viewModel) else {
                return false
            }
            // 작은 화면으로 내려 두었으면 뷰어를 다시 열어 원래 영상 자리로 돌려보냅니다.
            if viewModel.isMiniPlayer {
                viewModel.expand()
            }
            streamPlayer.syncFromPlayer(viewModel: viewModel, justRestored: true)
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
///
/// 앱이 배경으로 갈 때 PiP가 떠 있지 않으면 레이어에서 플레이어를 떼어 냅니다. AVPlayer는
/// `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`로 오디오만 계속 재생하고,
/// 앞으로 돌아오면 레이어에 다시 붙여 검은 화면이 남지 않게 합니다. PiP가 떠 있을 때는
/// 레이어를 떼지 않아 PiP가 끊기지 않습니다.
private struct SystemVideoPlayer: UIViewRepresentable {
    let player: AVPlayer
    /// 빈 곳이 없게 화면을 채울지 여부입니다.
    let fills: Bool
    /// 위쪽 막대가 숨겨져 있는지 여부입니다. 숨겨져 있으면 화면 위쪽 절반의 아래 쓸기를
    /// 동영상 닫기가 아니라 위쪽 막대 꺼내기로 넘깁니다.
    let isChromeHidden: Bool
    /// 플레이어를 다시 묶은 횟수입니다. 이 값이 바뀌면 레이어와 PiP 연결을 다시 맞춥니다(플랜 B).
    let recoveryCount: Int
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
        weak var view: VideoPlayerLayerView?
        var currentPlayer: AVPlayer?
        /// 배경 전환과 PiP가 서로 꼬이지 않게 레이어 연결 상태를 관리합니다.
        var surface = VideoSurfaceState()
        var lastRecoveryCount = 0
        var cancellables: Set<AnyCancellable> = []
        var isObserving = false

        func installObserversIfNeeded() {
            guard !isObserving else {
                return
            }
            isObserving = true
            let center = NotificationCenter.default
            center.publisher(for: UIApplication.didEnterBackgroundNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.applicationDidEnterBackground() }
                .store(in: &cancellables)
            center.publisher(for: UIApplication.willEnterForegroundNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.applicationWillEnterForeground() }
                .store(in: &cancellables)
            center.publisher(for: UIApplication.didBecomeActiveNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.applicationDidBecomeActive() }
                .store(in: &cancellables)
        }

        func applicationDidEnterBackground() {
            apply(surface.handle(.enteredBackground, hasPlayer: currentPlayer != nil))
        }

        func applicationWillEnterForeground() {
            apply(surface.handle(.willEnterForeground, hasPlayer: currentPlayer != nil))
        }

        func applicationDidBecomeActive() {
            let action = surface.handle(.becameActive, hasPlayer: currentPlayer != nil)
            if action != .none {
                apply(action)
                return
            }
            // 상태 기계가 떼어 둔 것으로 모르는 빈 레이어(검은 화면)도 복귀 때는 확실히 다시 붙입니다.
            guard !surface.isPictureInPictureActive, let view, let currentPlayer,
                  view.playerLayer.player !== currentPlayer
            else {
                return
            }
            view.attachPlayer(currentPlayer, fills: fills == true)
            view.layoutIfNeeded()
            MediaStreamPlayer.activatePlaybackAudioSession()
        }

        /// PiP가 받아들여진 생명 주기 사건을 레이어 상태에 반영합니다.
        func pictureInPictureEvent(_ event: PictureInPictureLifecycleEvent) {
            switch event {
            case .willStart, .didStart:
                apply(surface.handle(.pictureInPictureDidStart, hasPlayer: currentPlayer != nil))
            case .didStop, .failedToStart:
                apply(surface.handle(.pictureInPictureDidStop, hasPlayer: currentPlayer != nil))
            case .willStop:
                break
            }
        }

        /// 플랜 B: 레이어에 플레이어를 다시 붙이고 PiP 연결도 새로 맞춥니다.
        func recoveryRequested() {
            apply(surface.handle(.recoveryRequested, hasPlayer: currentPlayer != nil))
        }

        func apply(_ action: VideoSurfaceAction) {
            guard let view else {
                return
            }
            switch action {
            case .none:
                break
            case .detachPlayer:
                view.playerLayer.player = nil
            case .attachPlayer:
                guard let currentPlayer else {
                    return
                }
                view.attachPlayer(currentPlayer, fills: fills == true)
                view.layoutIfNeeded()
                MediaStreamPlayer.activatePlaybackAudioSession()
            case .attachPlayerAndRefreshPictureInPicture:
                guard let currentPlayer else {
                    return
                }
                view.attachPlayer(currentPlayer, fills: fills == true)
                view.layoutIfNeeded()
                MediaStreamPlayer.activatePlaybackAudioSession()
                pictureInPicture?.attach(to: view.playerLayer, player: currentPlayer)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> VideoPlayerLayerView {
        let view = VideoPlayerLayerView()
        view.backgroundColor = .black
        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.currentPlayer = player
        coordinator.pictureInPicture = pictureInPicture
        coordinator.fills = fills
        coordinator.lastRecoveryCount = recoveryCount
        coordinator.installObserversIfNeeded()
        view.attachPlayer(player, fills: fills)
        coordinator.gestures.attach(to: view, holdAndPinch: false)
        pictureInPicture.onSurfaceEvent = { [weak coordinator] event in
            coordinator?.pictureInPictureEvent(event)
        }
        pictureInPicture.attach(to: view.playerLayer, player: player)
        return view
    }

    static func dismantleUIView(_ view: VideoPlayerLayerView, coordinator: Coordinator) {
        // 뷰어가 닫히면 떠 있던 화면 속 화면 창도 정리하고 레이어 연결을 끊습니다.
        coordinator.pictureInPicture?.stopIfActive()
        coordinator.view = nil
        coordinator.currentPlayer = nil
        coordinator.cancellables.removeAll()
        view.playerLayer.player = nil
    }

    func updateUIView(_ view: VideoPlayerLayerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.pictureInPicture = pictureInPicture
        let playerChanged = coordinator.currentPlayer !== player || view.playerLayer.player !== player
        let recovered = coordinator.lastRecoveryCount != recoveryCount
        if playerChanged || recovered {
            coordinator.currentPlayer = player
            coordinator.lastRecoveryCount = recoveryCount
            if recovered {
                // 플랜 B: 레이어에 플레이어를 다시 붙이고 PiP 연결도 새로 맞춥니다.
                coordinator.recoveryRequested()
            } else {
                switch coordinator.surface.handlePlayerReplaced(hasPlayer: true) {
                case .detachPlayer:
                    view.playerLayer.player = nil
                case .attachPlayer, .attachPlayerAndRefreshPictureInPicture, .none:
                    view.attachPlayer(player, fills: fills)
                    pictureInPicture.attach(to: view.playerLayer, player: player)
                }
            }
        }
        context.coordinator.gestures.onTap = onTap
        context.coordinator.gestures.onClose = onClose
        context.coordinator.gestures.isChromeHidden = isChromeHidden
        // 손가락으로 바꾼 설정을 덮어쓰지 않도록 설정이 바뀔 때만 넣습니다.
        if context.coordinator.fills != fills {
            context.coordinator.fills = fills
            view.attachPlayer(player, fills: fills)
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
