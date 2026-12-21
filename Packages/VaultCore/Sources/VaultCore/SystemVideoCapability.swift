import Foundation

/// 시스템 플레이어(AVFoundation)가 영상 트랙 하나를 화면에 그릴 수 있는지 판단할 때 쓰는 값입니다.
public struct SystemVideoTrackInfo: Equatable, Sendable {
    /// 시스템 플레이어가 이 트랙을 재생할 수 있다고 답했는지 여부입니다.
    public var isPlayable: Bool
    /// 시스템 디코더가 이 트랙을 디코딩할 수 있다고 답했는지 여부입니다.
    public var isDecodable: Bool
    /// 영상의 가로 픽셀 크기입니다. 알 수 없으면 0입니다.
    public var width: Double
    /// 영상의 세로 픽셀 크기입니다. 알 수 없으면 0입니다.
    public var height: Double

    public init(isPlayable: Bool, isDecodable: Bool, width: Double, height: Double) {
        self.isPlayable = isPlayable
        self.isDecodable = isDecodable
        self.width = width
        self.height = height
    }

    /// 이 트랙을 시스템 플레이어가 화면에 그릴 수 있는지 여부입니다.
    ///
    /// 재생과 디코딩이 모두 된다고 해도 크기가 0이면 그릴 화면이 없습니다.
    public var canRenderVideo: Bool {
        isPlayable && isDecodable && width > 0 && height > 0
    }
}

/// 시스템 플레이어(AVPlayer)가 한 동영상 파일의 영상을 그릴 수 있는지 판정할 때 쓰는 값입니다.
///
/// 확장자가 `.mp4`여도 파일 안의 영상 코덱이 시스템 디코더에 없으면(VP9·AV1·10비트 H.264,
/// `hev1`로 표시된 HEVC 등) 소리만 나오고 화면에는 오디오 아이콘만 보입니다.
/// 어떤 코덱을 재생할 수 있는지는 기기·OS의 AVFoundation이 답한 값으로 판정합니다.
/// 그래서 재생 엔진은 확장자만 믿지 않고 자산의 트랙 정보로 이 값(`canRenderVideo`)을
/// 만든 뒤 시스템 플레이어와 대체 재생기(VLCKit) 중 하나를 고릅니다.
public struct SystemVideoCapability: Equatable, Sendable {
    /// 자산 전체를 시스템 플레이어가 재생할 수 있다고 답했는지 여부입니다.
    public var assetIsPlayable: Bool
    /// 자산 안의 영상 트랙 정보입니다. 오디오만 있는 파일이면 빈 목록입니다.
    public var videoTracks: [SystemVideoTrackInfo]

    public init(assetIsPlayable: Bool, videoTracks: [SystemVideoTrackInfo]) {
        self.assetIsPlayable = assetIsPlayable
        self.videoTracks = videoTracks
    }

    /// 시스템 플레이어가 영상을 그려 보여 줄 수 있는지 여부입니다.
    ///
    /// 자산이 재생 가능하다고 하면서, 재생·디코딩할 수 있고 크기도 있는 영상 트랙이
    /// 하나 이상 있어야 `true`입니다. 영상 트랙이 없는 파일도 `false`입니다.
    public var canRenderVideo: Bool {
        assetIsPlayable && videoTracks.contains(where: \.canRenderVideo)
    }
}
