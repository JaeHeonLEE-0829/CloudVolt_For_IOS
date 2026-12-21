// swiftlint:disable type_body_length
import SwiftUI
import VaultCore
#if canImport(AVKit)
    import AVFoundation
    import AVKit
#endif

#if canImport(AVKit)
    /// 스트리밍 URL로 만든 `AVPlayer`를 `MediaViewModel` 상태에 맞춰 움직입니다.
    ///
    /// 동영상·오디오 플레이어 뷰가 함께 씁니다. 재생 위치는 플레이어가 0.5초마다
    /// 뷰 모델에 알려주고(`syncPlaybackPosition`), 재생·일시정지·속도·시크는
    /// 뷰 모델 상태가 바뀔 때 뷰가 이 객체의 메서드를 불러 플레이어에 전합니다.
    ///
    /// 이 객체는 만들어질 때의 항목 ID와 재생 세션 토큰(`PlaybackSessionToken`)에 묶입니다.
    /// 시간 관찰·길이 알림·PiP 복귀·재생 상태 콜백은 모두 토큰과 세대를 들고 와,
    /// 항목을 넘기거나 세션을 다시 묶은 뒤에는 느린 콜백 하나도 지금 뷰 모델을 건드리지 못합니다.
    @MainActor
    @Observable
    final class MediaStreamPlayer {
        /// 현재 플레이어입니다. 스트리밍 URL이 없으면 `nil`입니다.
        private(set) var player: AVPlayer?
        /// 소리를 끈 상태인지 여부입니다. 뷰어의 음소거 단추가 바꿉니다.
        private(set) var isMuted = false
        /// 화면 속 화면(PiP) 창이 떠 있는 동안 `true`입니다.
        ///
        /// PiP 창의 재생·일시정지 단추는 플레이어를 직접 움직여 뷰 모델을 거치지 않습니다.
        /// 그동안은 플레이어의 실제 재생 상태를 시간 관찰 주기마다 뷰 모델에 비춥니다.
        @ObservationIgnored
        var observesExternalPlayback = false

        @ObservationIgnored
        private var timeObserver: Any?
        @ObservationIgnored
        private weak var boundViewModel: MediaViewModel?
        /// 이 플레이어가 묶인 재생 세션 토큰입니다. 현재 세대와 다르면 콜백을 거절합니다.
        @ObservationIgnored
        private var boundToken: PlaybackSessionToken?
        /// 이 플레이어가 묶인 항목 ID입니다.
        @ObservationIgnored
        private var boundItemID: String?
        /// 이 플레이어를 만들 때 연 스트림 주소입니다.
        @ObservationIgnored
        private var boundURL: URL?
        /// 항목이 바뀐 뒤 늦게 도착한 이전 플레이어의 콜백을 버리는 데 씁니다.
        @ObservationIgnored
        private var generation = 0
        /// PiP가 시작된 시각과 마지막으로 외부 재생을 뷰 모델에 비춘 시각입니다.
        /// PiP 복귀 직후 위치가 얼마나 움직였어야 정상인지 판단하는 데 씁니다.
        @ObservationIgnored
        private var pipStartedAt: Date?
        @ObservationIgnored
        private var lastExternalSyncAt: Date?

        /// 이 플레이어가 지금 화면의 항목·세션·주소에 묶여 있는지 여부입니다.
        func isBound(to viewModel: MediaViewModel) -> Bool {
            guard let boundToken, let boundItemID, boundViewModel === viewModel else {
                return false
            }
            return viewModel.playbackSession.isCurrent(boundToken)
                && viewModel.currentItem?.id == boundItemID
                && viewModel.currentStreamURL == boundURL
        }

        /// 스트리밍 URL로 플레이어를 만들고 길이와 이어보기 위치를 맞춥니다.
        /// URL이 `nil`이면 이전 플레이어만 정리합니다.
        ///
        /// 동영상인데 AVFoundation이 영상 트랙을 그리지 못하면(확장자가 `.mp4`여도
        /// 안의 코덱이 시스템 디코더에 없는 경우) 소리만 나오고 화면에는 오디오
        /// 아이콘만 나옵니다. 그때는 플레이어를 만들지 않고 대체 재생기(VLC)로
        /// 넘기도록 뷰 모델에 기록합니다.
        func prepare(url: URL?, viewModel: MediaViewModel, allowsFallback: Bool) async {
            teardown()
            guard let url, let token = viewModel.playbackToken, let itemID = viewModel.currentItem?.id else {
                return
            }
            let currentGeneration = generation
            boundViewModel = viewModel
            boundToken = token
            boundItemID = itemID
            boundURL = url
            Self.activatePlaybackAudioSession()
            guard let needsFallback = await recordFallbackIfNeeded(
                url: url,
                viewModel: viewModel,
                allowsFallback: allowsFallback,
                token: token,
                generation: currentGeneration
            ), !needsFallback, currentGeneration == generation, isBound(to: viewModel) else {
                return
            }
            await startPlayer(url: url, viewModel: viewModel, token: token, generation: currentGeneration)
        }

        /// 준비된 스트림 주소로 새 AVPlayer를 만들어 시간 관찰·길이·이어보기 위치·재생을 맞춥니다.
        private func startPlayer(
            url: URL,
            viewModel: MediaViewModel,
            token: PlaybackSessionToken,
            generation currentGeneration: Int
        ) async {
            let newPlayer = AVPlayer(url: url)
            newPlayer.isMuted = isMuted
            // PiP 창에서 다시 재생할 때도 고른 배속을 따르도록 기본 속도를 맞춥니다.
            newPlayer.defaultRate = Float(viewModel.effectiveRate)
            // 느린 회선에서 잠깐 멈췄다 이어 봐도 화면과 소리가 같은 시계를 따르게 합니다.
            newPlayer.automaticallyWaitsToMinimizeStalling = true
            // 앱이 백그라운드로 가도 오디오를 계속 재생합니다.
            // 영상 표면(AVPlayerLayer)은 VideoPlayerLayerView가 배경에서 따로 떼어 냅니다.
            newPlayer.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            player = newPlayer
            timeObserver = newPlayer.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                queue: .main
            ) { [weak self] time in
                let seconds = time.seconds
                Task { @MainActor [weak self] in
                    self?.playerDidAdvance(to: seconds, token: token, generation: currentGeneration)
                }
            }
            let loaded = await loadDuration(
                of: newPlayer.currentItem,
                viewModel: viewModel,
                token: token,
                generation: currentGeneration
            )
            guard loaded, currentGeneration == generation, isBound(to: viewModel) else {
                return
            }
            if viewModel.position > 0 {
                await newPlayer.seek(to: CMTime(seconds: viewModel.position, preferredTimescale: 600))
            }
            guard currentGeneration == generation, isBound(to: viewModel) else {
                return
            }
            if viewModel.isPlaying {
                newPlayer.play()
                newPlayer.rate = Float(viewModel.effectiveRate)
            }
        }

        /// 항목에서 길이를 읽어 뷰 모델에 알립니다. 읽지 못하면 오류를 보고합니다.
        /// 준비하는 사이에 항목이 바뀌거나 취소됐으면 `false`입니다.
        private func loadDuration(
            of item: AVPlayerItem?,
            viewModel: MediaViewModel,
            token: PlaybackSessionToken,
            generation: Int
        ) async -> Bool {
            do {
                let duration = try await item?.asset.load(.duration)
                guard generation == self.generation, viewModel.playbackSession.isCurrent(token) else {
                    return false
                }
                if let duration, duration.isNumeric {
                    viewModel.reportDuration(duration.seconds, token: token)
                }
                return true
            } catch {
                guard generation == self.generation, !(error is CancellationError),
                      viewModel.playbackSession.isCurrent(token)
                else {
                    return false
                }
                let nsError = error as NSError
                viewModel.reportPlaybackFailure(
                    errorDomain: nsError.domain,
                    errorCode: nsError.code,
                    token: token
                )
                return false
            }
        }

        /// 뷰 모델의 재생 여부를 플레이어에 전합니다.
        ///
        /// 끝까지 재생한 뒤 다시 재생하면 뷰 모델 위치가 0으로 돌아가므로,
        /// 플레이어가 끝에 머물러 있으면 먼저 처음으로 옮깁니다. PiP 창에서 이어 재생할 때는
        /// 뷰 모델 위치가 잠깐 뒤처져 있을 수 있으므로 플레이어를 되돌리지 않습니다.
        func setPlaying(_ isPlaying: Bool, viewModel: MediaViewModel) {
            guard let player else {
                return
            }
            guard isBound(to: viewModel) else {
                // 다른 항목·이전 세대의 플레이어는 이 상태 변화에 반응하지 않고 즉시 놓아 줍니다.
                teardown()
                return
            }
            guard isPlaying else {
                player.pause()
                return
            }
            let rate = Float(viewModel.effectiveRate)
            let playerSeconds = player.currentTime().seconds
            let restartsFromEnd = viewModel.duration > 0
                && viewModel.position <= 0.5
                && playerSeconds.isFinite
                && playerSeconds >= viewModel.duration - 0.5
            if !playerSeconds.isFinite || restartsFromEnd {
                player.seek(
                    to: CMTime(seconds: max(0, viewModel.position), preferredTimescale: 600)
                )
            }
            player.defaultRate = rate
            player.play()
            player.rate = rate
        }

        /// 재생 중일 때만 속도를 바로 반영합니다. PiP 창에서 다시 재생할 때도 이 속도를 씁니다.
        func setRate(_ rate: Double, isPlaying: Bool) {
            if let boundViewModel, !isBound(to: boundViewModel) {
                teardown()
                return
            }
            player?.defaultRate = Float(rate)
            if isPlaying {
                player?.rate = Float(rate)
            }
        }

        /// 소리를 끄거나 켭니다. 화질을 바꾸며 플레이어를 새로 열 때도 이 값을 이어 갑니다.
        func setMuted(_ muted: Bool) {
            guard isMuted != muted else {
                return
            }
            isMuted = muted
            player?.isMuted = muted
        }

        /// 뷰 모델이 옮긴 위치로 플레이어를 옮깁니다. `rate`를 주면 멈춰 있을 때 그 속도로 다시 재생합니다.
        func seek(to seconds: TimeInterval, resumingAt rate: Double? = nil) {
            guard let player else {
                return
            }
            if let boundViewModel, !isBound(to: boundViewModel) {
                teardown()
                return
            }
            guard seconds.isFinite else {
                return
            }
            let target = boundViewModel.map {
                PlaybackHealthEvaluator.clampedPosition(seconds, duration: $0.duration)
            } ?? max(0, seconds)
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
            // 끝에서 멈춘 플레이어는 처음으로 옮겨도 스스로 다시 재생하지 않습니다(한 영상 반복).
            if let rate, player.rate == 0 {
                player.play()
                player.rate = Float(rate)
            }
            lastExternalSyncAt = Date()
        }

        /// 플레이어를 멈추고 시간 관찰을 해제합니다.
        func teardown() {
            generation += 1
            if let timeObserver, let player {
                player.removeTimeObserver(timeObserver)
            }
            timeObserver = nil
            player?.pause()
            player = nil
            boundViewModel = nil
            boundToken = nil
            boundItemID = nil
            boundURL = nil
            observesExternalPlayback = false
            pipStartedAt = nil
            lastExternalSyncAt = nil
        }

        // MARK: - 화면 속 화면(PiP) 연동

        /// PiP가 시작되면 부릅니다. 지금 세션의 플레이어일 때만 외부 재생 추적을 켭니다.
        ///
        /// 안전 모드에서는 주기적 추적을 켜지 않고 PiP가 끝날 때 한 번만 맞춥니다.
        func pictureInPictureDidStart(viewModel: MediaViewModel, safeMode: Bool) {
            guard isBound(to: viewModel) else {
                return
            }
            pipStartedAt = Date()
            lastExternalSyncAt = Date()
            observesExternalPlayback = !safeMode
        }

        /// PiP 창의 실제 재생 위치·재생 여부를 뷰 모델에 맞춥니다.
        ///
        /// PiP에서 원래 화면으로 복귀하거나 PiP가 끝날 때 부릅니다. 복귀 직후에는 잘못된 재생을
        /// 즉시 멈추고 신뢰하는 위치로 다시 맞추거나(가벼운 자가 복구), 플레이어를 새로 묶습니다.
        /// 이전 항목·이전 세션의 PiP 콜백이면 뷰 모델을 건드리지 않고 `false`를 돌려줍니다.
        @discardableResult
        func syncFromPlayer(viewModel: MediaViewModel, justRestored: Bool = true) -> Bool {
            guard let player else {
                return false
            }
            guard isBound(to: viewModel) else {
                // 이전 항목·이전 세대의 PiP 콜백입니다. 지금 상태는 건드리지 못하고 정리됩니다.
                teardown()
                return false
            }
            guard let token = boundToken else {
                return false
            }
            let bindingDecision = PlaybackHealthEvaluator.evaluateBinding(
                currentToken: viewModel.playbackToken,
                currentItemID: viewModel.currentItem?.id,
                currentURL: viewModel.currentStreamURL,
                boundToken: boundToken,
                boundItemID: boundItemID,
                boundURL: boundURL,
                playerAssetURL: Self.assetURL(of: player.currentItem),
                viewModelPosition: viewModel.position,
                duration: viewModel.duration
            )
            if apply(bindingDecision, player: player, viewModel: viewModel, token: token) {
                return false
            }
            let elapsed: TimeInterval = if let lastExternalSyncAt {
                Date().timeIntervalSince(lastExternalSyncAt)
            } else if let pipStartedAt {
                Date().timeIntervalSince(pipStartedAt)
            } else {
                0
            }
            let seconds = player.currentTime().seconds
            let timelineDecision = PlaybackHealthEvaluator.evaluateTimeline(
                position: seconds,
                duration: viewModel.duration,
                lastKnownPosition: viewModel.position,
                rate: viewModel.effectiveRate,
                elapsedSinceLastSync: elapsed,
                justRestoredFromPiP: justRestored
            )
            if apply(timelineDecision, player: player, viewModel: viewModel, token: token) {
                return true
            }
            syncPlaybackState(from: player, viewModel: viewModel, token: token)
            viewModel.syncPlaybackPosition(seconds, token: token)
            lastExternalSyncAt = Date()
            return true
        }

        // MARK: - 플레이어 시간 관찰

        private func playerDidAdvance(to seconds: TimeInterval, token: PlaybackSessionToken, generation: Int) {
            guard generation == self.generation, let player, let viewModel = boundViewModel else {
                return
            }
            guard isBound(to: viewModel), boundToken == token else {
                // 항목이 바뀐 뒤 늦게 도착한 이전 플레이어의 시간 콜백입니다. 소리를 멈추고 놓습니다.
                teardown()
                return
            }
            let bindingDecision = PlaybackHealthEvaluator.evaluateBinding(
                currentToken: viewModel.playbackToken,
                currentItemID: viewModel.currentItem?.id,
                currentURL: viewModel.currentStreamURL,
                boundToken: boundToken,
                boundItemID: boundItemID,
                boundURL: boundURL,
                playerAssetURL: Self.assetURL(of: player.currentItem),
                viewModelPosition: viewModel.position,
                duration: viewModel.duration
            )
            if apply(bindingDecision, player: player, viewModel: viewModel, token: token) {
                return
            }
            let timelineDecision = PlaybackHealthEvaluator.evaluateTimeline(
                position: seconds,
                duration: viewModel.duration,
                lastKnownPosition: viewModel.position,
                rate: viewModel.effectiveRate,
                elapsedSinceLastSync: Self.timeObserverInterval,
                justRestoredFromPiP: false
            )
            if apply(timelineDecision, player: player, viewModel: viewModel, token: token) {
                return
            }
            if observesExternalPlayback {
                syncPlaybackState(from: player, viewModel: viewModel, token: token)
                lastExternalSyncAt = Date()
            }
            viewModel.syncPlaybackPosition(seconds, token: token)
        }

        /// 자가 점검 판정을 실행합니다. 복구·해제까지 처리했으면 `true`입니다.
        private func apply(
            _ decision: PlaybackHealthDecision,
            player: AVPlayer,
            viewModel: MediaViewModel,
            token: PlaybackSessionToken
        ) -> Bool {
            switch decision {
            case .healthy:
                return false
            case .releaseStale:
                teardown()
                return true
            case let .resync(reason, position):
                resync(player: player, to: position, reason: reason, viewModel: viewModel, token: token)
                return true
            case let .rebind(reason, position):
                // 잘못된 재생을 즉시 멈추고 신뢰하는 위치를 남긴 뒤 플레이어를 완전히 새로 묶습니다.
                player.pause()
                viewModel.syncPlaybackPosition(position, token: token)
                teardown()
                viewModel.rebindPlayback(reason: reason, token: token)
                return true
            }
        }

        /// 잘못된 재생을 즉시 멈추고 신뢰하는 위치로 옮긴 뒤, 재생 중이었으면 다시 이어 갑니다.
        private func resync(
            player: AVPlayer,
            to position: TimeInterval,
            reason: PlaybackRecoveryReason,
            viewModel: MediaViewModel,
            token: PlaybackSessionToken
        ) {
            player.pause()
            let target = PlaybackHealthEvaluator.clampedPosition(position, duration: viewModel.duration)
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
            viewModel.resyncPlayback(to: target, reason: reason, token: token)
            if viewModel.isPlaying {
                let rate = Float(viewModel.effectiveRate)
                player.defaultRate = rate
                player.play()
                player.rate = rate
            }
            lastExternalSyncAt = Date()
        }

        /// 플레이어의 재생 여부를 뷰 모델에 반영합니다. 재생 중이 아니라 잠시 버퍼를 채우는
        /// 동안(`waitingToPlayAtSpecifiedRate`)은 재생 중으로 봅니다.
        private func syncPlaybackState(from player: AVPlayer, viewModel: MediaViewModel, token: PlaybackSessionToken) {
            switch player.timeControlStatus {
            case .paused:
                viewModel.syncPlaybackState(isPlaying: false, token: token)
            case .playing, .waitingToPlayAtSpecifiedRate:
                viewModel.syncPlaybackState(isPlaying: true, token: token)
            @unknown default:
                break
            }
        }

        /// AVFoundation이 이 주소의 영상 트랙을 그릴 수 없다고 답하면 대체 재생기로
        /// 넘기도록 뷰 모델에 기록하고 `true`를 돌려줍니다.
        ///
        /// 준비하는 사이에 다른 항목으로 넘어갔거나 취소됐으면 `nil`입니다.
        /// 판단하지 못했거나 시스템 플레이어로 그릴 수 있으면 `false`입니다.
        private func recordFallbackIfNeeded(
            url: URL,
            viewModel: MediaViewModel,
            allowsFallback: Bool,
            token: PlaybackSessionToken,
            generation: Int
        ) async -> Bool? {
            guard allowsFallback, viewModel.currentItem?.kind == .video else {
                return false
            }
            let capability = await SystemVideoProbe.capability(of: url)
            guard generation == self.generation, !Task.isCancelled, viewModel.playbackSession.isCurrent(token) else {
                return nil
            }
            guard let capability, !capability.canRenderVideo, let itemID = viewModel.currentItem?.id else {
                return false
            }
            viewModel.useFallbackPlayback(for: itemID, token: token)
            return true
        }

        /// 플레이어의 현재 자산 주소입니다. 기대한 주소와 다르면 다른 영상이 재생되고 있다는 뜻입니다.
        private static func assetURL(of item: AVPlayerItem?) -> URL? {
            (item?.asset as? AVURLAsset)?.url
        }

        private static let timeObserverInterval: TimeInterval = 0.5

        /// 무음 스위치가 켜져 있어도 소리가 나도록 재생 세션으로 바꿉니다.
        ///
        /// 동영상 재생에 맞는 모드로 두어 PiP·AirPlay·백그라운드에서도 소리와 화면이 같은 시계를 따릅니다.
        static func activatePlaybackAudioSession() {
            #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .moviePlayback)
                try? session.setActive(true)
            #endif
        }
    }

    /// 스트림 주소와 재생 세대를 함께 묶은 작업 식별자입니다.
    /// 복구·재바인딩으로 세대가 바뀌면 작업이 다시 돌아 플레이어를 새로 만듭니다.
    struct PlaybackStreamBinding: Hashable {
        let url: URL?
        let generation: Int
    }

    extension View {
        /// 뷰 모델의 스트리밍 URL·재생 세대·재생 상태 변화를 실제 플레이어에 연결합니다.
        func mediaStreamPlayback(
            viewModel: MediaViewModel,
            streamPlayer: MediaStreamPlayer,
            allowsFallback: Bool = true
        ) -> some View {
            task(id: PlaybackStreamBinding(
                url: viewModel.currentStreamURL,
                generation: viewModel.playbackSession.generation
            )) {
                // 기본 앱처럼 열면 바로 재생합니다.
                if viewModel.currentStreamURL != nil, !viewModel.isPlaying {
                    viewModel.togglePlay()
                }
                await streamPlayer.prepare(
                    url: viewModel.currentStreamURL,
                    viewModel: viewModel,
                    allowsFallback: allowsFallback
                )
            }
            .onChange(of: viewModel.isPlaying) { _, isPlaying in
                streamPlayer.setPlaying(isPlaying, viewModel: viewModel)
            }
            .onChange(of: viewModel.effectiveRate) { _, rate in
                streamPlayer.setRate(rate, isPlaying: viewModel.isPlaying)
            }
            .onChange(of: viewModel.seekCount) { _, _ in
                streamPlayer.seek(
                    to: viewModel.position,
                    resumingAt: viewModel.isPlaying ? viewModel.effectiveRate : nil
                )
            }
            .onDisappear {
                streamPlayer.teardown()
            }
        }
    }
#endif
// swiftlint:enable type_body_length
