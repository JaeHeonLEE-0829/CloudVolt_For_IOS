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
}

#if canImport(AVFoundation) && canImport(ImageIO)
    import AVFoundation
    import CoreGraphics
    import ImageIO

    /// AVAssetImageGenerator로 동영상 프레임 썸네일(JPEG)을 만드는 생성기입니다.
    /// Range Read 기반 자산(`VaultStreamingAssetFactory`)과 함께 쓰면 전체를
    /// 내려받지 않고 필요한 구간만 읽어 썸네일을 만들 수 있습니다.
    public enum VideoThumbnailGenerator {
        /// 자산 길이의 `atFraction` 지점 프레임을 긴 변 `maxPixelSize` 이하
        /// JPEG로 반환합니다.
        public static func makeThumbnail(
            asset: AVAsset,
            atFraction fraction: Double = VideoThumbnailPosition.defaultFraction,
            maxPixelSize: Int
        ) async throws -> Data {
            let duration = try await asset.load(.duration)
            let durationSeconds = CMTimeGetSeconds(duration)
            guard durationSeconds.isFinite, durationSeconds > 0 else {
                throw MediaThumbnailError.frameExtractionFailed
            }
            let targetSeconds = durationSeconds
                * VideoThumbnailPosition.clampedFraction(fraction)
            let time = CMTime(seconds: targetSeconds, preferredTimescale: 600)

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            let maxSize = CGFloat(max(1, maxPixelSize))
            generator.maximumSize = CGSize(width: maxSize, height: maxSize)
            // 정확한 프레임보다 빠른 탐색을 우선합니다.
            generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)

            let image: CGImage = try await withCheckedThrowingContinuation { continuation in
                generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, cgImage, _, result, error in
                    if result == .succeeded, let cgImage {
                        continuation.resume(returning: cgImage)
                    } else {
                        _ = error
                        continuation.resume(
                            throwing: MediaThumbnailError.frameExtractionFailed
                        )
                    }
                }
            }
            return try JPEGEncoder.encode(image)
        }
    }
#endif
