import Foundation
import VaultCore

#if canImport(AVFoundation)
    import AVFoundation

    /// 시스템 플레이어(AVFoundation)가 스트림의 영상 트랙을 디코딩해 그릴 수 있는지
    /// 자산 정보로 확인합니다.
    ///
    /// 파일을 끝까지 읽지 않고 AVFoundation이 자산에서 꺼내 주는 트랙 정보만 씁니다.
    /// 확장자가 `.mp4`여도 안의 코덱이 시스템 디코더에 없으면 영상 트랙이 재생·디코딩
    /// 불가로 나오는데, AVKit은 그 파일을 오디오로 보고 오디오 아이콘만 띄웁니다.
    /// 트랙 정보를 읽지 못하면 판단을 보류(`nil`)해 기존처럼 시스템 플레이어로 엽니다.
    @MainActor
    enum SystemVideoProbe {
        /// 자산의 영상 재생 능력을 확인합니다. 내용을 판단하지 못하면 `nil`입니다.
        static func capability(of url: URL) async -> SystemVideoCapability? {
            let asset = AVURLAsset(url: url)
            do {
                let assetIsPlayable = try await asset.load(.isPlayable)
                let tracks = try await asset.loadTracks(withMediaType: .video)
                var videoTracks: [SystemVideoTrackInfo] = []
                for track in tracks {
                    let isPlayable = try await track.load(.isPlayable)
                    let isDecodable = try await track.load(.isDecodable)
                    let size = try await track.load(.naturalSize)
                    videoTracks.append(
                        SystemVideoTrackInfo(
                            isPlayable: isPlayable,
                            isDecodable: isDecodable,
                            width: Double(size.width),
                            height: Double(size.height)
                        )
                    )
                }
                return SystemVideoCapability(
                    assetIsPlayable: assetIsPlayable,
                    videoTracks: videoTracks
                )
            } catch {
                // 취소·연결 오류는 파일 내용을 판단한 결과가 아니므로 보류합니다.
                return nil
            }
        }
    }
#endif
