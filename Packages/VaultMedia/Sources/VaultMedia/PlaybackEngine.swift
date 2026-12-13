import Foundation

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
    public static let vlcFallbackExtensions: Set<String> = [
        "mkv", "avi", "wmv", "flv", "webm",
    ]

    public static func preferredEngineKind(fileExtension: String) -> PlaybackEngineKind {
        let ext = MediaContentTypes.normalizedExtension(fileExtension)
        return vlcFallbackExtensions.contains(ext) ? .vlcFallback : .avFoundation
    }
}

/// VLCKit 폴백 재생 엔진의 경계입니다.
///
/// VaultMedia는 VLCKit에 의존하지 않습니다. 실제 VLCKit 연동은 앱 계층
/// 어댑터가 이 프로토콜을 구현해 맡으며, 재생 URL은 토큰 보호 루프백
/// 프록시(`LoopbackStreamServer`)가 발급한 주소여야 합니다.
/// `pause`/`stop`/`seek`는 UI 스레드에서 즉시 호출할 수 있도록 동기
/// 메서드로 두었으므로, 상태를 가진 구현은 내부 동기화를 스스로 책임져야 합니다.
public protocol VLCPlaybackEngine: Sendable {
    /// 루프백 프록시 URL 재생을 시작합니다.
    func play(url: URL) async throws
    func pause()
    func stop()
    /// 0.0~1.0 비율 위치로 이동합니다.
    func seek(to fraction: Double)
}

/// VLCKit이 아직 연결되지 않았을 때 쓰는 자리표시 엔진입니다.
/// 재생 시도 시 한국어 오류를 던져 UI가 안내를 보여줄 수 있게 합니다.
public struct VLCUnavailableEngine: VLCPlaybackEngine {
    public let fileExtension: String

    public init(fileExtension: String) {
        self.fileExtension = MediaContentTypes.normalizedExtension(fileExtension)
    }

    public func play(url _: URL) async throws {
        throw PlaybackError.engineUnavailable(fileExtension: fileExtension)
    }

    public func pause() {}
    public func stop() {}
    public func seek(to _: Double) {}
}
