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
        /// 플레이어 시간과 1초 넘게 다르면 먼저 그 위치로 옮깁니다.
        func setPlaying(_ isPlaying: Bool, viewModel: MediaViewModel) {
            guard let player else {
                return
            }
            guard isPlaying else {
                player.pause()
                return
            }
            let playerSeconds = player.currentTime().seconds
            if !playerSeconds.isFinite || abs(playerSeconds - viewModel.position) > 1 {
                player.seek(
                    to: CMTime(seconds: viewModel.position, preferredTimescale: 600)
                )
            }
            player.play()
            player.rate = Float(viewModel.effectiveRate)
        }

        /// 재생 중일 때만 속도를 바로 반영합니다.
        func setRate(_ rate: Double, isPlaying: Bool) {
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
        }

        private func playerDidAdvance(to seconds: TimeInterval, generation: Int) {
            guard generation == self.generation else {
                return
            }
            boundViewModel?.syncPlaybackPosition(seconds)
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
        private static func activatePlaybackAudioSession() {
            #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .default)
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
