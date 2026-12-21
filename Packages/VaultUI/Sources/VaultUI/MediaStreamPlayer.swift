import SwiftUI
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
        /// 항목이 바뀐 뒤 늦게 도착한 이전 플레이어의 콜백을 버리는 데 씁니다.
        @ObservationIgnored
        private var generation = 0

        /// 스트리밍 URL로 플레이어를 만들고 길이와 이어보기 위치를 맞춥니다.
        /// URL이 `nil`이면 이전 플레이어만 정리합니다.
        ///
        /// 동영상인데 AVFoundation이 영상 트랙을 그리지 못하면(확장자가 `.mp4`여도
        /// 안의 코덱이 시스템 디코더에 없는 경우) 소리만 나오고 화면에는 오디오
        /// 아이콘만 나옵니다. 그때는 플레이어를 만들지 않고 대체 재생기(VLC)로
        /// 넘기도록 뷰 모델에 기록합니다.
        func prepare(url: URL?, viewModel: MediaViewModel, allowsFallback: Bool) async {
            teardown()
            guard let url else {
                return
            }
            let currentGeneration = generation
            boundViewModel = viewModel
            Self.activatePlaybackAudioSession()
            guard let needsFallback = await recordFallbackIfNeeded(
                url: url,
                viewModel: viewModel,
                allowsFallback: allowsFallback,
                generation: currentGeneration
            ), !needsFallback else {
                return
            }
            let newPlayer = AVPlayer(url: url)
            newPlayer.isMuted = isMuted
            // PiP 창에서 다시 재생할 때도 고른 배속을 따르도록 기본 속도를 맞춥니다.
            newPlayer.defaultRate = Float(viewModel.effectiveRate)
            // 느린 회선에서 잠깐 멈췄다 이어 봐도 화면과 소리가 같은 시계를 따르게 합니다.
            newPlayer.automaticallyWaitsToMinimizeStalling = true
            player = newPlayer
            timeObserver = newPlayer.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                queue: .main
            ) { [weak self] time in
                let seconds = time.seconds
                Task { @MainActor [weak self] in
                    self?.playerDidAdvance(to: seconds, generation: currentGeneration)
                }
            }
            let loaded = await loadDuration(
                of: newPlayer.currentItem,
                viewModel: viewModel,
                generation: currentGeneration
            )
            guard loaded else {
                return
            }
            if viewModel.position > 0 {
                await newPlayer.seek(to: CMTime(seconds: viewModel.position, preferredTimescale: 600))
            }
            guard currentGeneration == generation else {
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
            generation: Int
        ) async -> Bool {
            do {
                let duration = try await item?.asset.load(.duration)
                guard generation == self.generation else {
                    return false
                }
                if let duration, duration.isNumeric {
                    viewModel.duration = duration.seconds
                }
                return true
            } catch {
                guard generation == self.generation, !(error is CancellationError) else {
                    return false
                }
                let nsError = error as NSError
                viewModel.reportPlaybackFailure(
                    errorDomain: nsError.domain,
                    errorCode: nsError.code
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
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
            // 끝에서 멈춘 플레이어는 처음으로 옮겨도 스스로 다시 재생하지 않습니다(한 영상 반복).
            if let rate, player.rate == 0 {
                player.play()
                player.rate = Float(rate)
            }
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
            observesExternalPlayback = false
        }

        /// 플레이어의 실제 재생 위치와 재생 여부를 뷰 모델에 맞춥니다.
        ///
        /// PiP 창에서 원래 화면으로 복귀하거나 PiP가 끝날 때 불러, 시각과 재생 상태가
        /// 어긋난 채 남지 않게 합니다.
        func syncFromPlayer(viewModel: MediaViewModel) {
            guard let player else {
                return
            }
            syncPlaybackState(from: player, viewModel: viewModel)
            let seconds = player.currentTime().seconds
            if seconds.isFinite, seconds >= 0 {
                viewModel.syncPlaybackPosition(seconds)
            }
        }

        private func playerDidAdvance(to seconds: TimeInterval, generation: Int) {
            guard generation == self.generation else {
                return
            }
            if observesExternalPlayback, let player, let viewModel = boundViewModel {
                syncPlaybackState(from: player, viewModel: viewModel)
            }
            boundViewModel?.syncPlaybackPosition(seconds)
        }

        /// 플레이어의 재생 여부를 뷰 모델에 반영합니다. 재생 중이 아니라 잠시 버퍼를 채우는
        /// 동안(`waitingToPlayAtSpecifiedRate`)은 재생 중으로 봅니다.
        private func syncPlaybackState(from player: AVPlayer, viewModel: MediaViewModel) {
            switch player.timeControlStatus {
            case .paused:
                viewModel.syncPlaybackState(isPlaying: false)
            case .playing, .waitingToPlayAtSpecifiedRate:
                viewModel.syncPlaybackState(isPlaying: true)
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
            generation: Int
        ) async -> Bool? {
            guard allowsFallback, viewModel.currentItem?.kind == .video else {
                return false
            }
            let capability = await SystemVideoProbe.capability(of: url)
            guard generation == self.generation, !Task.isCancelled else {
                return nil
            }
            guard let capability, !capability.canRenderVideo, let itemID = viewModel.currentItem?.id else {
                return false
            }
            viewModel.useFallbackPlayback(for: itemID)
            return true
        }

        /// 무음 스위치가 켜져 있어도 소리가 나도록 재생 세션으로 바꿉니다.
        ///
        /// 동영상 재생에 맞는 모드로 두어 PiP·AirPlay에서도 소리와 화면이 같은 시계를 따릅니다.
        private static func activatePlaybackAudioSession() {
            #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .moviePlayback)
                try? session.setActive(true)
            #endif
        }
    }

    extension View {
        /// 뷰 모델의 스트리밍 URL·재생 상태 변화를 실제 플레이어에 연결합니다.
        func mediaStreamPlayback(
            viewModel: MediaViewModel,
            streamPlayer: MediaStreamPlayer,
            allowsFallback: Bool = true
        ) -> some View {
            task(id: viewModel.currentStreamURL) {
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
