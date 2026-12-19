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

    private var hasStarted = false
    /// 움짤처럼 짧은 파일은 "시작"으로 치기 전에 끝날 수 있습니다.
    private var hasProgressed = false
    private var ignoresTimeUntil: TimeInterval = 0

    public init() {}

    public mutating func noteSeek(now: TimeInterval) {
        ignoresTimeUntil = now + Self.seekSettleTime
    }

    public mutating func event(for sample: FallbackPlaybackSample, now: TimeInterval) -> Event {
        switch sample.phase {
        case .failed:
            return .failed
        case .ended:
            // VLC는 열 수 없는 파일도 오류 없이 "끝남"으로 알려 줄 때가 있습니다.
            return hasStarted || hasProgressed || sample.time > 0 ? .ended : .failed
        case .active:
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
