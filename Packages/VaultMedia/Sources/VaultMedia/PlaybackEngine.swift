import Foundation
import VaultCore

/// 재생에 사용할 엔진 종류입니다.
public enum PlaybackEngineKind: Equatable, Sendable {
    /// AVFoundation + `VaultResourceLoaderDelegate` 경로입니다.
    case avFoundation
    /// AVFoundation이 못 여는 형식을 위한 VLCKit 폴백 경로입니다.
    /// 실제 재생은 루프백 프록시 URL을 VLCKit에 넘기는 앱 어댑터가 맡습니다.
    case vlcFallback
}

/// 파일 확장자로 재생 엔진을 고르는 라우터입니다.
public enum MediaPlaybackRouter {
    /// AVFoundation이 열지 못해 VLCKit 폴백이 필요한 확장자입니다.
    public static let vlcFallbackExtensions: Set<String> = VaultFileKind.fallbackAudioExtensions.union([
        "mkv", "avi", "wmv", "flv", "webm",
        "divx", "xvid", "mpg", "mpeg", "mpe", "m2v", "vob", "m2ts", "mts", "3gp", "3g2",
        "ogv", "ogm", "rm", "rmvb", "asf", "f4v", "mxf",
    ])

    public static func preferredEngineKind(fileExtension: String) -> PlaybackEngineKind {
        let ext = MediaContentTypes.normalizedExtension(fileExtension)
        return vlcFallbackExtensions.contains(ext) ? .vlcFallback : .avFoundation
    }
}

/// 폴백 플레이어를 주기적으로 읽은 값입니다.
public struct FallbackPlaybackSample: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case active
        case ended
        case failed
    }

    public var phase: Phase
    public var time: TimeInterval
    /// 플레이어가 아직 모르면 0입니다.
    public var duration: TimeInterval

    public init(phase: Phase, time: TimeInterval, duration: TimeInterval) {
        self.phase = phase
        self.time = time
        self.duration = duration
    }
}

/// 폴백 플레이어의 값을 화면이 반영할 변화로 바꿉니다.
public struct FallbackPlaybackTracker: Sendable {
    public enum Event: Equatable, Sendable {
        case none
        /// 첫 장면이 나왔습니다. 이어보기 위치로 옮길 시점입니다.
        case started
        case advanced(to: TimeInterval)
        case ended
        case failed
    }

    /// 길이를 모르는 파일은 이만큼(초) 재생된 뒤 시작한 것으로 봅니다.
    static let unknownDurationGrace: TimeInterval = 2
    /// 시크 직후에는 플레이어가 잠시 이전 위치를 알려 줍니다.
    static let seekSettleTime: TimeInterval = 1
    /// 위치가 이만큼(초) 그대로면 버퍼링으로 봅니다. 0.5초마다 읽으므로 한 번 같은 값은 넘깁니다.
    static let bufferingDelay: TimeInterval = 0.9

    private var hasStarted = false
    /// 움짤처럼 짧은 파일은 "시작"으로 치기 전에 끝날 수 있습니다.
    private var hasProgressed = false
    private var ignoresTimeUntil: TimeInterval = 0
    /// 마지막으로 알려 준(또는 옮겨 간) 위치와 그때의 길이입니다.
    private var lastTime: TimeInterval = 0
    private var lastDuration: TimeInterval = 0
    /// 위치가 마지막으로 움직인 때와 그 위치입니다.
    private var movedAt: TimeInterval = 0
    private var movedTime: TimeInterval = 0

    public init() {}

    public mutating func noteSeek(to time: TimeInterval, now: TimeInterval) {
        lastTime = time
        ignoresTimeUntil = now + Self.seekSettleTime
    }

    /// 영상을 여는 중이거나, 재생 중인데 위치가 움직이지 않는지 여부입니다. VLC의 버퍼링 상태는 재생 중에도 켜져 있어 믿지 않습니다.
    public mutating func isBuffering(time: TimeInterval, isPlaying: Bool, now: TimeInterval) -> Bool {
        if !isPlaying || time != movedTime {
            movedTime = time
            movedAt = now
        }
        return !hasProgressed || now - movedAt >= Self.bufferingDelay
    }

    /// VLC는 스트림이 끊겨도 오류 없이 "끝남"으로 알려 줍니다. 끝이 아직 멀면 끊긴 것으로 봅니다.
    /// 형식에 따라 길이가 어림값이라 10초나 5% 안쪽은 끝까지 본 것으로 칩니다.
    private var stoppedEarly: Bool {
        lastDuration > 0 && lastDuration - lastTime > max(10, lastDuration * 0.05)
    }

    public mutating func event(for sample: FallbackPlaybackSample, now: TimeInterval) -> Event {
        switch sample.phase {
        case .failed:
            return .failed
        case .ended:
            // VLC는 열 수 없는 파일도 오류 없이 "끝남"으로 알려 줄 때가 있습니다.
            guard hasStarted || hasProgressed || sample.time > 0 else {
                return .failed
            }
            return stoppedEarly ? .failed : .ended
        case .active:
            if now >= ignoresTimeUntil {
                lastTime = sample.time
                lastDuration = sample.duration
            }
            if sample.time > 0 {
                hasProgressed = true
            }
            if !hasStarted {
                guard sample.time > 0, sample.duration > 0 || sample.time >= Self.unknownDurationGrace else {
                    return .none
                }
                hasStarted = true
                return .started
            }
            return now < ignoresTimeUntil ? .none : .advanced(to: sample.time)
        }
    }
}
