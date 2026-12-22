import AVFoundation
import AVKit
import Combine
import SwiftUI
import UIKit
import VaultCore

/// 스트리밍 URL로 만든 `AVPlayer`와 그것을 그리는 시스템 플레이어 화면을 하나씩만 가집니다.
///
/// 뷰 모델이 소유하고 뷰어와 작은 화면이 함께 씁니다. 화면을 오갈 때 플레이어를 새로 만들지
/// 않으므로 영상·재생 위치·PiP가 끊기지 않습니다. 항목이 바뀌거나 닫힐 때만 뷰 모델이 정리합니다.
@MainActor
@Observable
final class MediaStreamPlayer {
    /// 현재 플레이어입니다. 스트리밍 URL이 없으면 `nil`입니다.
    private(set) var player: AVPlayer?
    /// 화면 속 화면(PiP) 창이 떠 있는지 여부입니다.
    private(set) var isPictureInPictureActive = false

    @ObservationIgnored
    private var loadedController: AVPlayerViewController?
    @ObservationIgnored
    private var pictureInPictureDelegate: PictureInPictureDelegate?
    @ObservationIgnored
    private var timeObserver: Any?
    @ObservationIgnored
    private var rateObserver: (any NSObjectProtocol)?
    @ObservationIgnored
    private var bufferingObserver: AnyCancellable?
    @ObservationIgnored
    private var failureObserver: (any NSObjectProtocol)?
    @ObservationIgnored
    private var stallTask: Task<Void, Never>?
    /// 재생 도중 스트림이 마지막으로 끊긴 항목과 위치입니다. 같은 자리에서 또 끊기면 다시 열지 않고 알립니다.
    @ObservationIgnored
    private var lastBreak: (itemID: String?, position: TimeInterval)?
    @ObservationIgnored
    private var prepareTask: Task<Void, Never>?
    /// 지금 열었거나 여는 중인 주소입니다. 같은 주소는 다시 열지 않습니다.
    @ObservationIgnored
    private var openedURL: URL?
    @ObservationIgnored
    private weak var boundViewModel: MediaViewModel?
    /// 항목이 바뀐 뒤 늦게 도착한 이전 플레이어의 콜백을 버리는 데 씁니다.
    @ObservationIgnored
    private var generation = 0
    /// 재생 중에 앱을 나가면 PiP로 저절로 넘어갈지 여부입니다. 재생 설정에서 켜고 끕니다.
    @ObservationIgnored
    var startsPictureInPictureAutomatically = true {
        didSet {
            if let loadedController {
                applyPictureInPictureSetting(to: loadedController)
            }
        }
    }

    /// 뷰어와 작은 화면이 번갈아 품는 단 하나의 시스템 플레이어 화면입니다.
    var controller: AVPlayerViewController {
        if let loadedController {
            return loadedController
        }
        let controller = AVPlayerViewController()
        let delegate = PictureInPictureDelegate(controller: controller) { [weak self] in
            self?.isPictureInPictureActive = $0
        }
        applyPictureInPictureSetting(to: controller)
        controller.delegate = delegate
        controller.player = player
        pictureInPictureDelegate = delegate
        loadedController = controller
        return controller
    }

    /// 화면을 채운 영상은 `canStart…FromInline`을 꺼도 시스템이 PiP를 띄우므로, 설정을 끄면 PiP 허용 자체를 끕니다.
    private func applyPictureInPictureSetting(to controller: AVPlayerViewController) {
        controller.canStartPictureInPictureAutomaticallyFromInline = startsPictureInPictureAutomatically
        controller.allowsPictureInPicturePlayback = startsPictureInPictureAutomatically
    }

    /// 뷰 모델의 지금 주소를 엽니다. 이미 열었거나 여는 중이면 그대로 이어 씁니다.
    ///
    /// 여는 작업은 뷰가 아니라 이 객체에 묶여 있어, 준비하는 사이에 작은 화면으로 내려도 이어집니다.
    func open(viewModel: MediaViewModel, allowsFallback: Bool) {
        guard let url = viewModel.currentStreamURL, url != openedURL else {
            return
        }
        teardown()
        openedURL = url
        boundViewModel = viewModel
        viewModel.startPlaybackOnce()
        viewModel.setBuffering(true)
        let currentGeneration = generation
        prepareTask = Task { [weak self, weak viewModel] in
            guard let self, let viewModel else {
                return
            }
            await prepare(url: url, viewModel: viewModel, allowsFallback: allowsFallback, generation: currentGeneration)
            // 열지 못했거나 대체 재생기로 넘겼으면 더 기다리지 않습니다.
            if currentGeneration == generation, bufferingObserver == nil {
                viewModel.setBuffering(false)
            }
        }
    }

    /// 플레이어를 만들고 길이와 이어보기 위치를 맞춥니다.
    ///
    /// 동영상인데 AVFoundation이 영상 트랙을 그리지 못하면(확장자가 `.mp4`여도
    /// 안의 코덱이 시스템 디코더에 없는 경우) 소리만 나오고 화면에는 오디오
    /// 아이콘만 나옵니다. 그때는 플레이어를 만들지 않고 대체 재생기(VLC)로
    /// 넘기도록 뷰 모델에 기록합니다.
    private func prepare(url: URL, viewModel: MediaViewModel, allowsFallback: Bool, generation currentGeneration: Int) async {
        Self.activatePlaybackAudioSession()
        let needsFallback = await recordFallbackIfNeeded(
            url: url,
            viewModel: viewModel,
            allowsFallback: allowsFallback,
            generation: currentGeneration
        )
        // 판정하는 사이에 항목이 바뀌었으면 `nil`, 대체 재생기로 넘겼으면 `true`입니다.
        guard needsFallback == false,
              let newPlayer = await makeLoadedPlayer(url: url, viewModel: viewModel, generation: currentGeneration)
        else {
            return
        }
        if viewModel.position > 0 {
            await newPlayer.seek(
                to: CMTime(seconds: viewModel.position, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        }
        guard currentGeneration == generation else {
            return
        }
        // 이어볼 위치로 옮긴 뒤부터 관찰해, 옮기기 전의 0초가 그 위치를 덮어쓰지 않게 합니다.
        observe(newPlayer, generation: currentGeneration)
        if viewModel.isPlaying {
            newPlayer.play()
            newPlayer.rate = Float(viewModel.effectiveRate)
        }
        observeBuffering(newPlayer)
    }

    private func observe(_ newPlayer: AVPlayer, generation currentGeneration: Int) {
        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in
                self?.playerDidAdvance(to: seconds, generation: currentGeneration)
            }
        }
        rateObserver = NotificationCenter.default.addObserver(
            forName: AVPlayer.rateDidChangeNotification,
            object: newPlayer,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.playerRateDidChange(generation: currentGeneration)
            }
        }
        watchForBreaks(newPlayer, generation: currentGeneration)
    }

    /// 플레이어를 만들고 길이를 읽어 뷰 모델에 알립니다.
    ///
    /// 스트림을 연 직후의 첫 읽기는 잠깐 실패할 수 있어 두 번 더 시도하고, 그래도 안 되면 오류를 보고합니다.
    /// 준비하는 사이에 항목이 바뀌거나 취소됐거나 끝내 읽지 못했으면 `nil`입니다.
    private func makeLoadedPlayer(url: URL, viewModel: MediaViewModel, generation currentGeneration: Int) async -> AVPlayer? {
        var retry = PlaybackStartRetry()
        while true {
            let newPlayer = AVPlayer(url: url)
            // PiP가 뜨지 않은 채 앱을 나가도 소리는 이어 냅니다.
            newPlayer.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            // 시스템 재생 단추나 PiP 창에서 다시 재생해도 고른 배속을 따릅니다.
            newPlayer.defaultRate = Float(viewModel.effectiveRate)
            player = newPlayer
            loadedController?.player = newPlayer
            do {
                let duration = try await newPlayer.currentItem?.asset.load(.duration)
                guard currentGeneration == generation else {
                    return nil
                }
                if let duration, duration.isNumeric {
                    viewModel.duration = duration.seconds
                }
                return newPlayer
            } catch {
                guard currentGeneration == generation, !(error is CancellationError) else {
                    return nil
                }
                let nsError = error as NSError
                switch retry.recordFailure(domain: nsError.domain, code: nsError.code) {
                case let .retry(delay):
                    try? await Task.sleep(for: .seconds(delay))
                    guard currentGeneration == generation, !Task.isCancelled else {
                        return nil
                    }
                case .reportFailure:
                    viewModel.reportPlaybackFailure(errorDomain: nsError.domain, errorCode: nsError.code)
                    return nil
                case .giveUpSilently:
                    return nil
                }
            }
        }
    }

    /// 뷰 모델의 재생 여부를 플레이어에 전합니다.
    ///
    /// 끝까지 재생한 뒤 다시 재생하면 뷰 모델 위치가 0으로 돌아가므로,
    /// 플레이어 시간과 1초 넘게 다르면 먼저 그 위치로 옮깁니다.
    /// 시스템 단추나 PiP 창에서 이미 재생을 시작했으면 그대로 둡니다.
    func setPlaying(_ isPlaying: Bool, viewModel: MediaViewModel) {
        guard let player else {
            return
        }
        guard isPlaying else {
            player.pause()
            return
        }
        guard player.rate == 0 else {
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

    /// 재생 중일 때만 속도를 바로 반영합니다. 멈춰 있으면 다음에 재생할 때의 속도로만 남깁니다.
    func setRate(_ rate: Double, isPlaying: Bool) {
        player?.defaultRate = Float(rate)
        if isPlaying {
            player?.rate = Float(rate)
        }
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

    /// 플레이어를 멈추고 관찰을 해제합니다.
    func teardown() {
        generation += 1
        prepareTask?.cancel()
        prepareTask = nil
        openedURL = nil
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let rateObserver {
            NotificationCenter.default.removeObserver(rateObserver)
        }
        rateObserver = nil
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
        }
        failureObserver = nil
        bufferingObserver = nil
        stallTask?.cancel()
        stallTask = nil
        player?.pause()
        player = nil
        loadedController?.player = nil
        boundViewModel = nil
    }

    private func playerDidAdvance(to seconds: TimeInterval, generation: Int) {
        guard generation == self.generation, let viewModel = boundViewModel else {
            return
        }
        let seekCount = viewModel.seekCount
        viewModel.syncPlaybackPosition(seconds)
        // 한 영상 반복: PiP로 앱 밖에 있으면 화면 갱신이 멈춰 있으므로 여기서 바로 처음으로 옮깁니다.
        if viewModel.seekCount != seekCount {
            seek(to: viewModel.position, resumingAt: viewModel.effectiveRate)
        }
    }

    /// 시스템 재생 단추, PiP 창, 전화 등으로 멈추거나 다시 재생한 것을 뷰 모델에 맞춥니다.
    private func playerRateDidChange(generation: Int) async {
        guard generation == self.generation, let viewModel = boundViewModel, let player else {
            return
        }
        if player.rate != 0 {
            viewModel.syncPlaying(true)
            return
        }
        // 재생 막대를 끄는 동안의 짧은 멈춤은 멈춘 것으로 보지 않습니다.
        try? await Task.sleep(for: .milliseconds(300))
        guard generation == self.generation, player.rate == 0 else {
            return
        }
        // 끝에 닿아 멈춘 것이면 끝났을 때 할 일(반복·다음 영상)을 먼저 합니다.
        playerDidAdvance(to: player.currentTime().seconds, generation: generation)
        if generation == self.generation, player.rate == 0 {
            viewModel.syncPlaying(false)
        }
    }
}

/// 재생을 준비할 때 쓰는 도우미입니다.
private extension MediaStreamPlayer {
    /// AVFoundation이 이 주소의 영상 트랙을 그릴 수 없다고 답하면 대체 재생기로
    /// 넘기도록 뷰 모델에 기록하고 `true`를 돌려줍니다.
    ///
    /// 준비하는 사이에 다른 항목으로 넘어갔거나 취소됐으면 `nil`입니다.
    /// 판단하지 못했거나 시스템 플레이어로 그릴 수 있으면 `false`입니다.
    func recordFallbackIfNeeded(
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
    static func activatePlaybackAudioSession() {
        #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback)
            try? session.setActive(true)
        #endif
    }
}

/// 재생 도중 스트림이 끊겼을 때의 처리입니다.
private extension MediaStreamPlayer {
    /// 데이터를 기다리느라 멈춘 동안을 화면에 알립니다.
    func observeBuffering(_ newPlayer: AVPlayer) {
        bufferingObserver = newPlayer.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.boundViewModel?.setBuffering(status == .waitingToPlayAtSpecifiedRate)
            }
    }

    /// 시스템이 알리는 실패와, 알리지 않고 멈춰만 있는 경우를 함께 봅니다.
    func watchForBreaks(_ newPlayer: AVPlayer, generation currentGeneration: Int) {
        failureObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: newPlayer.currentItem,
            queue: .main
        ) { [weak self] notification in
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            let (domain, code) = (error?.domain ?? NSURLErrorDomain, error?.code ?? NSURLErrorNetworkConnectionLost)
            Task { @MainActor [weak self] in
                await self?.streamDidBreak(domain: domain, code: code, generation: currentGeneration)
            }
        }
        stallTask = Task { [weak self, weak newPlayer] in
            var detector = PlaybackStallDetector()
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let newPlayer else {
                    return
                }
                let loadedEnd = newPlayer.currentItem?.loadedTimeRanges.last?.timeRangeValue.end.seconds ?? 0
                let isWaiting = newPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate
                if detector.isStuck(isWaiting: isWaiting, loadedEnd: loadedEnd) {
                    // 다시 여는 동안 이 작업은 `teardown()`에서 취소되므로 따로 돌립니다.
                    Task { [weak self] in
                        await self?.streamDidBreak(
                            domain: NSURLErrorDomain,
                            code: NSURLErrorTimedOut,
                            generation: currentGeneration
                        )
                    }
                }
            }
        }
    }

    /// 재생 도중 스트림이 끊겼습니다. 주소를 새로 받아 보던 위치부터 한 번 다시 열고, 그래도 끊기면 알립니다.
    func streamDidBreak(domain: String, code: Int, generation: Int) async {
        guard generation == self.generation, let viewModel = boundViewModel else {
            return
        }
        let itemID = viewModel.currentItem?.id
        if let lastBreak, lastBreak.itemID == itemID, abs(lastBreak.position - viewModel.position) < 1 {
            self.lastBreak = nil
            player?.pause()
            viewModel.reportPlaybackFailure(errorDomain: domain, errorCode: code)
            return
        }
        lastBreak = (itemID, viewModel.position)
        await viewModel.loadCurrentContent()
        guard viewModel.currentItem?.id == itemID else {
            return
        }
        // 끊기면서 시스템이 멈춘 것은 사용자가 멈춘 것이 아니므로 이어서 재생합니다.
        viewModel.syncPlaying(viewModel.errorMessage == nil)
    }
}

/// PiP 창이 떴는지와 닫혔는지를 알리고, 앱을 나갈 때 저절로 뜬 창은 앱으로 돌아오면 닫아 원래 화면에서 잇습니다.
@MainActor
private final class PictureInPictureDelegate: NSObject, AVPlayerViewControllerDelegate {
    private weak var controller: AVPlayerViewController?
    private let onChange: @MainActor (Bool) -> Void
    private var isShowing = false
    /// 앱을 나가면서 저절로 뜬 창인지 여부입니다. PiP 단추로 직접 띄운 창은 돌아와도 닫지 않습니다.
    private var startedOnLeave = false

    init(controller: AVPlayerViewController, onChange: @escaping @MainActor (Bool) -> Void) {
        self.controller = controller
        self.onChange = onChange
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    private func showingDidChange(_ isShowing: Bool) {
        self.isShowing = isShowing
        startedOnLeave = isShowing && UIApplication.shared.applicationState != .active
        onChange(isShowing)
    }

    @objc private func appDidBecomeActive() {
        Task {
            // PiP 창의 복귀 단추로 돌아온 것이면 시스템이 스스로 닫을 시간을 줍니다.
            try? await Task.sleep(for: .milliseconds(300))
            guard startedOnLeave, UIApplication.shared.applicationState == .active,
                  let controller, let player = controller.player
            else {
                return
            }
            startedOnLeave = false
            let wasPlaying = player.rate != 0
            // 시스템 플레이어 화면에는 PiP를 끝내는 함수가 없어, 창이 닫힐 때까지(최대 2초) 허용을 꺼 둡니다.
            controller.allowsPictureInPicturePlayback = false
            for _ in 0 ..< 20 where isShowing {
                try? await Task.sleep(for: .milliseconds(100))
            }
            controller.allowsPictureInPicturePlayback = true
            if wasPlaying, player.rate == 0, controller.player === player {
                player.play()
            }
        }
    }

    nonisolated func playerViewControllerWillStartPictureInPicture(_: AVPlayerViewController) {
        MainActor.assumeIsolated { showingDidChange(true) }
    }

    nonisolated func playerViewController(
        _: AVPlayerViewController,
        failedToStartPictureInPictureWithError _: any Error
    ) {
        MainActor.assumeIsolated { showingDidChange(false) }
    }

    nonisolated func playerViewControllerDidStopPictureInPicture(_: AVPlayerViewController) {
        MainActor.assumeIsolated { showingDidChange(false) }
    }
}

extension View {
    /// 뷰 모델의 스트리밍 URL·재생 상태 변화를 실제 플레이어에 연결합니다.
    func mediaStreamPlayback(viewModel: MediaViewModel, allowsFallback: Bool = true) -> some View {
        let streamPlayer = viewModel.streamPlayer
        return onChange(of: viewModel.currentStreamURL, initial: true) { _, _ in
            streamPlayer.open(viewModel: viewModel, allowsFallback: allowsFallback)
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
    }
}
