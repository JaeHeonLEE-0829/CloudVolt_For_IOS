import Foundation
import MobileVLCKit
import Observation
import UIKit
import VaultMedia
import VaultUI

/// 루프백 프록시 URL을 VLCKit으로 재생하고, 상태를 `MediaViewModel`에 맞춥니다.
///
/// VLC 이벤트는 다른 스레드에서도 올 수 있어 델리게이트를 쓰지 않고, 화면이
/// 0.5초마다 `tick`을 불러 값을 읽습니다. 오디오 세션과 화면 꺼짐 방지는
/// VLCKit이 재생에 맞춰 스스로 켜고 끕니다.
@MainActor
@Observable
final class VLCVideoEngine {
    struct Track: Identifiable, Equatable {
        let id: Int32
        let title: String
    }

    /// 첫 장면이 나온 뒤 `true`입니다. 그 전에는 뒤에 있는 대표 장면을 보여 줍니다.
    private(set) var hasStarted = false
    private(set) var audioTracks: [Track] = []
    private(set) var subtitleTracks: [Track] = []
    private(set) var audioTrackID: Int32 = -1
    private(set) var subtitleTrackID: Int32 = -1
    /// 영상의 가로세로 크기입니다. 화면을 채울 배율을 셈할 때 씁니다. 알기 전에는 0입니다.
    private(set) var videoSize = CGSize.zero

    /// VLC가 영상을 그리는 뷰입니다.
    @ObservationIgnored
    let surface = UIView()
    @ObservationIgnored
    private var player: VLCMediaPlayer?
    @ObservationIgnored
    private var tracker = FallbackPlaybackTracker()
    @ObservationIgnored
    private var url: URL?
    /// 재생이 한 번이라도 움직였는지입니다. 새 플레이어의 "정지"와 끝난 뒤의 "정지"를 가릅니다.
    @ObservationIgnored
    private var wasActive = false
    /// 동영상 옆에 있던 자막 파일 주소입니다. 재생이 시작되면 플레이어에 붙입니다.
    @ObservationIgnored
    var subtitleURLs: [URL] = []
    /// 음성·자막 선택을 기억할 파일의 열쇠(항목 ID)입니다. 재생을 시작하기 전에 넣습니다.
    @ObservationIgnored
    var trackKey: String?
    /// 지난번에 고른 음성·자막 번호입니다. 그 트랙이 목록에 나타나면 고르고 비웁니다.
    @ObservationIgnored
    private var pendingAudio: Int32?
    @ObservationIgnored
    private var pendingSubtitle: Int32?
    /// 자막 글자 크기입니다(`SubtitleSize.relativeSize`).
    @ObservationIgnored
    private var subtitleRelativeSize = 16
    /// 재생 속도입니다. 되풀이하느라 새로 연 플레이어에도 다시 넣습니다.
    @ObservationIgnored
    private var rate: Float = 1

    /// 소리 없이 이보다 짧은 동영상(움짤)은 GIF처럼 되풀이합니다.
    private static let loopMaximumDuration: TimeInterval = 60
    /// 파일마다 고른 음성·자막 번호를 [음성, 자막]으로 담아 두는 곳입니다. 고르지 않은 쪽은 `noChoice`입니다.
    private static let trackChoicesKey = "vlc.trackChoices"
    private static let noChoice = -2

    var isReady: Bool {
        player != nil
    }

    /// `repeats`이면 VLC가 끝에서 스스로 처음으로 돌아가 되풀이합니다.
    func start(url: URL, repeats: Bool = false) {
        stop()
        // 기본 로그에는 파일 이름과 토큰이 든 주소가 남을 수 있어 모두 버립니다.
        VLCLibrary.shared().loggers = nil
        let player = VLCMediaPlayer()
        player.drawable = surface
        let media = VLCMedia(url: url)
        if repeats {
            media.addOption("input-repeat=65535")
        }
        // UTF-8이 아닌 자막은 한국어 Windows(CP949)로 읽습니다. 옛 SMI·SRT가 깨지지 않습니다.
        media.addOption("subsdec-encoding=CP949")
        player.media = media
        applySubtitleSize(to: player)
        let saved = trackKey.flatMap { savedChoices[$0] } ?? []
        pendingAudio = saved.first.flatMap { $0 == Self.noChoice ? nil : Int32($0) }
        pendingSubtitle = saved.last.flatMap { $0 == Self.noChoice ? nil : Int32($0) }
        player.play()
        self.player = player
        self.url = url
    }

    func stop() {
        guard let player else {
            return
        }
        self.player = nil
        tracker = FallbackPlaybackTracker()
        wasActive = false
        hasStarted = false
        audioTracks = []
        subtitleTracks = []
        player.stop()
        Task { @MainActor in
            // 정지는 비동기인데, VLCKit은 멈추기 전에 해제되면 앱을 죽일 수 있어 붙잡아 둡니다.
            repeat {
                try? await Task.sleep(for: .seconds(1))
            } while player.state != .stopped
        }
    }

    /// 여는 중에 멈추면 VLC가 재생을 끝내 버리므로, 시작 전 요청은 `tick`이 처리합니다.
    func setPlaying(_ isPlaying: Bool, position: TimeInterval) {
        guard let player, hasStarted else {
            return
        }
        guard isPlaying else {
            player.pause()
            return
        }
        if abs(Self.seconds(player.time) - position) > 1 {
            seek(to: position)
        }
        player.play()
    }

    func seek(to seconds: TimeInterval) {
        guard let player, hasStarted else {
            return
        }
        player.time = VLCTime(int: Int32(clamping: Int(seconds * 1_000)))
        tracker.noteSeek(to: seconds, now: ProcessInfo.processInfo.systemUptime)
    }

    func setRate(_ newRate: Double) {
        rate = Float(newRate)
        if hasStarted {
            player?.rate = rate
        }
    }

    func selectAudioTrack(_ id: Int32) {
        player?.currentAudioTrackIndex = id
        audioTrackID = id
        saveChoice(audio: Int(id), subtitle: nil)
    }

    func selectSubtitleTrack(_ id: Int32) {
        player?.currentVideoSubTitleIndex = id
        subtitleTrackID = id
        saveChoice(audio: nil, subtitle: Int(id))
    }

    func setSubtitleSize(_ relativeSize: Int) {
        subtitleRelativeSize = relativeSize
        if let player {
            applySubtitleSize(to: player)
        }
    }

    /// VLCKit 3은 이 설정을 공개 헤더에 두지 않아 이름으로 부릅니다. 없는 판에서는 기본 크기로 나옵니다.
    private func applySubtitleSize(to player: VLCMediaPlayer) {
        let selector = Selector(("setTextRendererFontSize:"))
        if player.responds(to: selector) {
            player.perform(selector, with: NSNumber(value: subtitleRelativeSize))
        }
    }

    private var savedChoices: [String: [Int]] {
        UserDefaults.standard.dictionary(forKey: Self.trackChoicesKey) as? [String: [Int]] ?? [:]
    }

    private func saveChoice(audio: Int?, subtitle: Int?) {
        guard let trackKey else {
            return
        }
        var choices = savedChoices
        // shortcut: 500개를 넘으면 모두 지우고 다시 모읍니다. 오래 안 본 것부터 지우려면 날짜를 함께 담으세요.
        if choices.count > 500 {
            choices = [:]
        }
        let old = choices[trackKey] ?? [Self.noChoice, Self.noChoice]
        choices[trackKey] = [audio ?? old.first ?? Self.noChoice, subtitle ?? old.last ?? Self.noChoice]
        UserDefaults.standard.set(choices, forKey: Self.trackChoicesKey)
    }

    /// 지난번에 고른 트랙이 목록에 나타났으면 고릅니다. 옆 자막은 재생이 시작된 뒤에야 목록에 들어옵니다.
    private func applySavedChoices(to player: VLCMediaPlayer) {
        if let id = pendingAudio, audioTracks.contains(where: { $0.id == id }) {
            pendingAudio = nil
            if player.currentAudioTrackIndex != id {
                player.currentAudioTrackIndex = id
            }
        }
        // 옆 자막이 다 들어온 뒤에 골라야, 늦게 들어온 자막이 선택을 바꾸지 않습니다.
        let hasExternalTracks = subtitleTracks.count > subtitleURLs.count
        if let id = pendingSubtitle, hasExternalTracks, subtitleTracks.contains(where: { $0.id == id }) {
            pendingSubtitle = nil
            if player.currentVideoSubTitleIndex != id {
                player.currentVideoSubTitleIndex = id
            }
        }
    }

    /// 플레이어의 지금 값을 읽어 뷰 모델에 반영합니다.
    func tick(viewModel: MediaViewModel) {
        guard let player else {
            viewModel.setBuffering(false)
            return
        }
        let duration = player.media.map { Self.seconds($0.length) } ?? 0
        if viewModel.duration <= 0, duration > 0 {
            viewModel.duration = duration
        }
        let state = player.state
        if state != .stopped {
            wasActive = true
        }
        let sample = FallbackPlaybackSample(
            phase: Self.phase(state, wasActive: wasActive),
            time: Self.seconds(player.time),
            duration: duration
        )
        let now = ProcessInfo.processInfo.systemUptime
        switch tracker.event(for: sample, now: now) {
        case .none:
            break
        case .started:
            didStart(player, viewModel: viewModel)
        case let .advanced(time):
            syncPosition(time, viewModel: viewModel)
        case .ended:
            finishOrLoop(viewModel: viewModel)
            return
        case .failed:
            stop()
            viewModel.reportPlaybackFailure(errorDomain: "VLCMediaPlayer", errorCode: 1)
            return
        }
        viewModel.setBuffering(tracker.isBuffering(time: sample.time, isPlaying: viewModel.isPlaying, now: now))
        refreshTracks(of: player)
        applySavedChoices(to: player)
        let size = player.videoSize
        if size.width > 0, size != videoSize {
            videoSize = size
        }
    }

    /// 첫 장면이 나온 때에 한 번, 옆 자막을 붙이고 속도·위치·멈춤을 뷰 모델에 맞춥니다.
    private func didStart(_ player: VLCMediaPlayer, viewModel: MediaViewModel) {
        hasStarted = true
        for (index, subtitle) in subtitleURLs.enumerated() {
            // 첫 자막은 바로 켜고, 나머지는 자막 메뉴에서 고를 수 있게 붙이기만 합니다.
            // 지난번에 고른 자막이 있으면 그것을 따르도록 바로 켜지 않습니다.
            _ = player.addPlaybackSlave(subtitle, type: .subtitle, enforce: index == 0 && pendingSubtitle == nil)
        }
        // 보통 속도일 때는 플레이어를 건드리지 않습니다(0.2.38과 같은 시작 순서).
        if rate != 1 {
            player.rate = rate
        }
        if viewModel.position > 1 {
            seek(to: viewModel.position)
        }
        if !viewModel.isPlaying {
            player.pause()
        }
    }
}

/// 재생이 시작된 뒤의 처리입니다: 위치 맞추기, 끝났을 때, 트랙 목록.
extension VLCVideoEngine {
    /// VLC가 자기 스레드에서 영상 레이어를 바꾸면 상위 뷰에 "배치 필요" 표시가 남아,
    /// 조절 막대와 페이지 넘기기가 멈춥니다. 메인 스레드에서 배치를 끝내 표시를 풉니다.
    func refreshLayout() {
        for view in sequence(first: surface, next: \.superview) {
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
    }

    private func syncPosition(_ time: TimeInterval, viewModel: MediaViewModel) {
        // 멈춘 채 옮긴 위치를 이전 시간으로 되돌리지 않습니다.
        guard viewModel.isPlaying else {
            return
        }
        // 끝에 닿았다고 알리면 뷰 모델이 재생을 멈춰, 움짤이 되풀이되지 않습니다.
        let loops = isLoopCandidate(viewModel) && viewModel.duration > 0
        viewModel.syncPlaybackPosition(loops ? max(0, min(time, viewModel.duration - 0.5)) : time)
    }

    private func finishOrLoop(viewModel: MediaViewModel) {
        if isLoopCandidate(viewModel), let url {
            // VLCKit은 같은 주소를 다시 넣으면 무시하고, 끝난 플레이어는 다시 틀어도 움직이지 않아 새로 엽니다.
            // 옆 자막은 재생을 시작할 때마다 붙여야 해서, 자막이 있으면 VLC에 되풀이를 맡기지 않고 매번 새로 엽니다.
            start(url: url, repeats: subtitleURLs.isEmpty)
            viewModel.syncPlaybackPosition(0)
        } else {
            finish(viewModel: viewModel)
        }
    }

    /// 움짤은 따로 고르지 않아도 되풀이하고, 동영상은 재생 설정에서 고른 대로 합니다.
    private func isLoopCandidate(_ viewModel: MediaViewModel) -> Bool {
        let isShortClip = audioTracks.isEmpty
            && max(viewModel.duration, viewModel.position) < Self.loopMaximumDuration
        guard viewModel.currentItem?.kind == .video else {
            return isShortClip
        }
        return switch viewModel.preferences.endBehavior {
        case .repeatOne: true
        case .playNext: false
        case .stop: isShortClip
        }
    }

    private func finish(viewModel: MediaViewModel) {
        stop()
        viewModel.syncPlaybackPosition(max(viewModel.duration, viewModel.position))
        // 길이를 모르는 파일은 위 호출로 멈추지 않습니다.
        if viewModel.isPlaying {
            viewModel.togglePlay()
        }
    }

    private func refreshTracks(of player: VLCMediaPlayer) {
        let audio = Self.tracks(ids: player.audioTrackIndexes, names: player.audioTrackNames).filter { $0.id >= 0 }
        if audio != audioTracks {
            audioTracks = audio
        }
        var subtitles = Self.tracks(ids: player.videoSubTitlesIndexes, names: player.videoSubTitlesNames)
        // 옆 자막은 목록 끝에 붙인 차례대로 들어오고 VLC가 "Track 1"처럼만 불러, 파일 이름으로 바꿔 보여 줍니다.
        let firstExternal = subtitles.count - subtitleURLs.count
        for (offset, url) in subtitleURLs.enumerated() where firstExternal + offset >= 0 {
            let index = firstExternal + offset
            if subtitles[index].id >= 0 {
                subtitles[index] = Track(id: subtitles[index].id, title: url.lastPathComponent)
            }
        }
        if subtitles != subtitleTracks {
            subtitleTracks = subtitles
        }
        if player.currentAudioTrackIndex != audioTrackID {
            audioTrackID = player.currentAudioTrackIndex
        }
        if player.currentVideoSubTitleIndex != subtitleTrackID {
            subtitleTrackID = player.currentVideoSubTitleIndex
        }
    }

    /// VLC는 트랙 번호와 이름을 따로 주고, "끄기" 항목은 번호 -1로 넣어 줍니다.
    private static func tracks(ids: [Any], names: [Any]) -> [Track] {
        zip(ids, names).compactMap { id, name in
            guard let id = (id as? NSNumber)?.int32Value, let name = name as? String else {
                return nil
            }
            return Track(id: id, title: id < 0 ? "끄기" : name)
        }
    }

    private static func phase(_ state: VLCMediaPlayerState, wasActive: Bool) -> FallbackPlaybackSample.Phase {
        switch state {
        case .ended: .ended
        // VLC는 끝난 직후 "정지"로 넘어가, 0.5초마다 읽으면 "끝남"을 놓칩니다.
        case .stopped where wasActive: .ended
        case .error: .failed
        default: .active
        }
    }

    private static func seconds(_ time: VLCTime) -> TimeInterval {
        TimeInterval(time.intValue) / 1_000
    }
}
