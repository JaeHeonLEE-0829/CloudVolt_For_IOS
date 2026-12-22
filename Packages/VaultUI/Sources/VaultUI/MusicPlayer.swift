import AVFoundation
import Combine
import MediaPlayer
import Observation
import UIKit
import VaultCore

/// 음악 플레이어입니다. 화면과 따로 살아 있어서 화면을 닫거나 폰을 잠가도 계속 재생합니다.
@MainActor
@Observable
public final class MusicPlayer {
    public private(set) var currentItem: VaultBrowserItem?
    private(set) var queue: MusicQueue?
    private(set) var isPlaying = false
    private(set) var isLoading = false
    /// 재생 중에 다음 부분을 받느라 소리가 잠깐 멈춘 상태입니다.
    private(set) var isBuffering = false
    var isBusy: Bool { isLoading || isBuffering }
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var title = ""
    private(set) var artist: String?
    private(set) var artwork: UIImage?
    private(set) var errorMessage: String?

    @ObservationIgnored
    let actions: MediaActions
    @ObservationIgnored
    private let player = AVPlayer()
    @ObservationIgnored
    private var items: [String: VaultBrowserItem] = [:]
    @ObservationIgnored
    private var loadTask: Task<Void, Never>?
    @ObservationIgnored
    private var pausedAt: Date?
    /// 사용자가 재생을 바라는지입니다. 불러오는 중에 멈췄거나, 멈춰 둔 채 통화가 끝났을 때 저절로 재생하지 않게 합니다.
    @ObservationIgnored
    private(set) var wantsPlayback = false
    @ObservationIgnored
    private var observers: Set<AnyCancellable> = []
    /// 불러오기가 이보다 오래 걸리면 멈춘 것으로 보고 다시 시도할 수 있게 오류로 바꿉니다.
    @ObservationIgnored
    var loadTimeout: Duration = .seconds(30)

    /// 멈춘 지 이만큼 지나면 앱이 잠들어 스트림이 끊겼을 수 있으므로 다시 엽니다.
    private static let streamLifetime: TimeInterval = 60

    init(actions: MediaActions) {
        self.actions = actions
    }

    // MARK: - 재생

    /// 누른 곡을 재생하고, 같은 폴더의 음악을 이어서 재생할 목록으로 둡니다.
    func play(_ item: VaultBrowserItem, in siblings: [VaultBrowserItem]) {
        if item.id == currentItem?.id, errorMessage == nil {
            resume()
            return
        }
        let songs = siblings.filter(\.playsInMusicPlayer)
        items = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        items[item.id] = item
        var newQueue = MusicQueue(ids: songs.map(\.id), currentID: item.id)
        newQueue.repeatMode = queue?.repeatMode ?? .off
        if queue?.isShuffled == true {
            newQueue.setShuffled(true)
        }
        queue = newQueue
        startObserving()
        loadCurrent()
    }

    func togglePlay() {
        // 오류가 난 뒤에는 누르면 항상 다시 시도합니다.
        if isPlaying, errorMessage == nil {
            pause()
        } else {
            resume()
        }
    }

    func pause() {
        wantsPlayback = false
        pausedAt = Date()
        player.pause()
    }

    func resume() {
        guard currentItem != nil else {
            return
        }
        wantsPlayback = true
        guard !isLoading else {
            player.play()
            return
        }
        let isStale = pausedAt.map { Date().timeIntervalSince($0) > Self.streamLifetime } ?? false
        if isStale || player.currentItem == nil || player.currentItem?.status == .failed {
            loadCurrent(at: position)
        } else {
            player.play()
        }
    }

    func next() {
        if queue?.advance(automatic: false) == true {
            loadCurrent()
        }
    }

    /// 3초 넘게 들었으면 처음부터, 아니면 이전 곡을 재생합니다.
    func previous() {
        if position <= 3, queue?.goBack() == true {
            loadCurrent()
        } else {
            seek(to: 0)
        }
    }

    func seek(to seconds: TimeInterval) {
        position = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        updateNowPlaying()
    }

    func toggleShuffle() {
        // 한 줄로 쓰면 queue를 고치는 도중에 다시 읽게 되어 앱이 종료됩니다(동시 접근 검사).
        let shuffled = queue?.isShuffled != true
        queue?.setShuffled(shuffled)
    }

    func cycleRepeatMode() {
        let modes = MusicQueue.RepeatMode.allCases
        if let mode = queue?.repeatMode, let index = modes.firstIndex(of: mode) {
            queue?.repeatMode = modes[(index + 1) % modes.count]
        }
    }

    /// 재생을 끝내고 작은 재생 막대도 없앱니다.
    func stop() {
        loadTask?.cancel()
        pause()
        player.replaceCurrentItem(with: nil)
        currentItem = nil
        queue = nil
        isLoading = false
        errorMessage = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 불러오기

    private func loadCurrent(at start: TimeInterval = 0) {
        guard let id = queue?.currentID, let item = items[id] else {
            return
        }
        loadTask?.cancel()
        player.replaceCurrentItem(with: nil)
        if currentItem?.id != item.id {
            title = (item.name as NSString).deletingPathExtension
            artist = nil
            artwork = nil
            duration = 0
        }
        currentItem = item
        position = start
        wantsPlayback = true
        pausedAt = nil
        errorMessage = nil
        isLoading = true
        updateNowPlaying()
        let task = Task {
            do {
                guard let url = try await actions.streamURL(item) else {
                    throw MediaActionUserError(message: "이 파일을 재생하지 못했어요.")
                }
                try Task.checkCancellation()
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                try AVAudioSession.sharedInstance().setActive(true)
                let asset = AVURLAsset(url: url)
                player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
                if start > 0 {
                    await player.seek(to: CMTime(seconds: start, preferredTimescale: 600))
                }
                try Task.checkCancellation()
                if wantsPlayback { player.play() }
                let length = try await asset.load(.duration)
                try Task.checkCancellation()
                duration = length.isNumeric ? length.seconds : 0
                isLoading = false
                updateNowPlaying()
                await loadTags(of: asset)
            } catch {
                if !Task.isCancelled {
                    fail(error)
                }
            }
        }
        loadTask = task
        failIfStillLoading(task)
    }

    private struct Tags: Sendable {
        var title: String?
        var artist: String?
        var artwork: Data?
    }

    /// 파일 안의 제목·가수·앨범 그림입니다. 없으면 파일 이름을 그대로 씁니다.
    private func loadTags(of asset: AVURLAsset) async {
        let tags = await Self.readTags(of: asset)
        guard !Task.isCancelled else {
            return
        }
        if let text = tags.title, !text.isEmpty {
            title = Self.repairedKorean(text)
        }
        if let text = tags.artist, !text.isEmpty {
            artist = Self.repairedKorean(text)
        }
        artwork = tags.artwork.flatMap(UIImage.init(data:))
        updateNowPlaying()
    }

    private nonisolated static func readTags(of asset: AVURLAsset) async -> Tags {
        var tags = Tags()
        for entry in await (try? asset.load(.commonMetadata)) ?? [] {
            switch entry.commonKey {
            case .commonKeyTitle?: tags.title = try? await entry.load(.stringValue)
            case .commonKeyArtist?: tags.artist = try? await entry.load(.stringValue)
            case .commonKeyArtwork?: tags.artwork = try? await entry.load(.dataValue)
            default: break
            }
        }
        return tags
    }

    /// 예전 MP3의 한글 태그(CP949)는 서유럽 글자로 잘못 읽히므로 되돌립니다.
    nonisolated static func repairedKorean(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value >= 0x80 }),
              let bytes = text.data(using: .isoLatin1)
        else {
            return text
        }
        let korean = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue))
        return String(data: bytes, encoding: String.Encoding(rawValue: korean)) ?? text
    }

    private func fail(_ error: Error) {
        isLoading = false
        // 멈춰 두지 않으면 곡이 없는데도 '기다리는 중'으로 남습니다.
        player.pause()
        player.replaceCurrentItem(with: nil)
        errorMessage = (error as? MediaActionUserError)?.message
            ?? "재생하지 못했어요. 연결을 확인하고 다시 눌러 주세요."
        updateNowPlaying()
        if let currentItem, !(error is MediaActionUserError) {
            let nsError = error as NSError
            actions.playbackDidFail(currentItem, nsError.domain, nsError.code)
        }
    }
}

// MARK: - 시스템 연동

private extension MusicPlayer {
    func startObserving() {
        guard observers.isEmpty else {
            return
        }
        // 전화나 이어폰 분리처럼 시스템이 멈춘 경우도 여기로 들어옵니다.
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.isBuffering = status == .waitingToPlayAtSpecifiedRate
                self?.playbackChanged(isPlaying: status != .paused)
            }
            .store(in: &observers)
        let center = NotificationCenter.default
        center.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in self?.songEnded(notification.object as? AVPlayerItem) }
            .store(in: &observers)
        center.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, let item = notification.object as? AVPlayerItem, item === player.currentItem else {
                    return
                }
                fail(item.error ?? URLError(.networkConnectionLost))
            }
            .store(in: &observers)
        center.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, wantsPlayback else {
                    return
                }
                let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                    resume()
                }
            }
            .store(in: &observers)
        _ = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor in self?.advance(to: seconds) }
        }
        registerRemoteCommands()
    }

    func failIfStillLoading(_ task: Task<Void, Never>) {
        let timeout = loadTimeout
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, isLoading, loadTask == task else {
                return
            }
            task.cancel()
            fail(MediaActionUserError(message: "불러오는 데 너무 오래 걸려요. 연결을 확인하고 다시 눌러 주세요."))
        }
    }

    func playbackChanged(isPlaying playing: Bool) {
        guard isPlaying != playing else {
            return
        }
        isPlaying = playing
        pausedAt = playing ? nil : Date()
        updateNowPlaying()
    }

    func advance(to seconds: TimeInterval) {
        if !isLoading, player.currentItem != nil, seconds.isFinite {
            position = seconds
        }
    }

    func songEnded(_ item: AVPlayerItem?) {
        guard let item, item === player.currentItem else {
            return
        }
        if queue?.advance(automatic: true) == true {
            loadCurrent()
        } else {
            pause()
            seek(to: 0)
        }
    }

    /// 잠금 화면과 제어 센터, 이어폰 버튼입니다. 시스템이 어느 스레드에서 불러도 안전하게 옮겨 실행합니다.
    func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, @MainActor @Sendable (MusicPlayer) -> Void)] = [
            (center.playCommand, { $0.resume() }),
            (center.pauseCommand, { $0.pause() }),
            (center.togglePlayPauseCommand, { $0.togglePlay() }),
            (center.nextTrackCommand, { $0.next() }),
            (center.previousTrackCommand, { $0.previous() }),
        ]
        for (command, action) in commands {
            command.addTarget { @Sendable [weak self] _ in
                Task { @MainActor in
                    if let self {
                        action(self)
                    }
                }
                return .success
            }
        }
        center.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(to: seconds) }
            return .success
        }
    }

    func updateNowPlaying() {
        // 재생을 끝낸 뒤 늦게 온 상태 알림이 잠금 화면에 끝난 곡을 되살리지 않게 합니다.
        guard currentItem != nil else {
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        info[MPMediaItemPropertyArtist] = artist
        info[MPMediaItemPropertyArtwork] = artwork.map(Self.nowPlayingArtwork)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// 시스템이 다른 스레드에서 그림을 달라고 하므로 메인 액터 밖에서 만듭니다.
    nonisolated static func nowPlayingArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
