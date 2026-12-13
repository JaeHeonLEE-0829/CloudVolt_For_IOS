import Foundation

/// 동영상 썸네일을 뽑을 위치(전체 길이 대비 비율)를 정규화합니다.
public enum VideoThumbnailPosition {
    /// 기본 위치는 전체 길이의 10% 지점입니다. 검은 첫 프레임을 피하기 위함입니다.
    public static let defaultFraction = 0.1

    /// 비율을 0.0~1.0 범위로 자릅니다. NaN은 기본값으로 바꿉니다.
    public static func clampedFraction(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return defaultFraction }
        return min(1.0, max(0.0, fraction))
    }

    /// 전체 길이와 비율로 실제 추출 시각(초)을 계산합니다.
    ///
    /// 길이가 유한하지 않거나 0 이하이면 `nil`입니다(라이브 스트림 등).
    /// 비율이 1.0이면 마지막 프레임이 없을 수 있어 끝에서 조금 앞당깁니다.
    public static func targetSeconds(durationSeconds: Double, fraction: Double) -> Double? {
        guard durationSeconds.isFinite, durationSeconds > 0 else { return nil }
        let target = durationSeconds * clampedFraction(fraction)
        guard target < durationSeconds else {
            return max(0, durationSeconds - min(0.5, durationSeconds / 2))
        }
        return target
    }
}

#if canImport(AVFoundation) && canImport(ImageIO)
    import AVFoundation
    import CoreGraphics
    import ImageIO

    /// AVAssetImageGenerator로 동영상 프레임 썸네일(JPEG)을 만드는 생성기입니다.
    ///
    /// 자산은 보통 `VideoThumbnailService`가 루프백 프록시 URL로 만든
    /// `AVURLAsset`이며, Range 요청이 1MB 블록 캐시를 거쳐 공급되므로
    /// 전체를 내려받지 않고 필요한 구간만 읽어 썸네일을 만듭니다.
    /// AVFoundation이 열지 못하는 형식(MKV/AVI/WMV/FLV 등)의 VLCKit
    /// 폴백은 라이브러리 도입 결정 전까지 경계(`VLCPlaybackEngine`)만
    /// 유지하고 여기서 처리하지 않습니다.
    public enum VideoThumbnailGenerator {
        /// 자산 길이의 `atFraction` 지점(기본 10%) 프레임을 긴 변
        /// `maxPixelSize` 이하 JPEG로 반환합니다.
        public static func makeThumbnail(
            asset: AVAsset,
            atFraction fraction: Double = VideoThumbnailPosition.defaultFraction,
            maxPixelSize: Int
        ) async throws -> Data {
            let duration = try await asset.load(.duration)
            guard let targetSeconds = VideoThumbnailPosition.targetSeconds(
                durationSeconds: CMTimeGetSeconds(duration),
                fraction: fraction
            ) else {
                throw MediaThumbnailError.frameExtractionFailed
            }
            // 오디오 전용 자산 등 영상 트랙이 없으면 프레임이 없습니다.
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard !videoTracks.isEmpty else {
                throw MediaThumbnailError.frameExtractionFailed
            }
            let time = CMTime(seconds: targetSeconds, preferredTimescale: 600)

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            let maxSize = CGFloat(max(1, maxPixelSize))
            generator.maximumSize = CGSize(width: maxSize, height: maxSize)
            // 정확한 프레임보다 빠른 탐색(키프레임)을 우선합니다.
            generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)

            do {
                let (image, _) = try await generator.image(at: time)
                return try JPEGEncoder.encode(image)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as MediaThumbnailError {
                throw error
            } catch {
                // 원본 오류에는 URL·경로가 섞일 수 있어 한국어 메시지로 바꿉니다.
                throw MediaThumbnailError.frameExtractionFailed
            }
        }

        /// 렌디션 단계로 크기를 지정하는 편의 메서드입니다.
        public static func makeThumbnail(
            asset: AVAsset,
            rendition: ThumbnailRendition,
            atFraction fraction: Double = VideoThumbnailPosition.defaultFraction
        ) async throws -> Data {
            try await makeThumbnail(
                asset: asset,
                atFraction: fraction,
                maxPixelSize: rendition.maxPixelSize
            )
        }
    }
#endif
