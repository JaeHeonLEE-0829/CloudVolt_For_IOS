import Foundation

/// 썸네일 디코딩 전 제한 검사입니다. Apple 프레임워크 없이도 테스트할 수
/// 있도록 순수 함수로 분리했습니다.
public enum ImageThumbnailLimits {
    /// 원본 바이트 수가 48MB 제한 안인지 검사합니다.
    public static func validateByteCount(_ byteCount: Int) throws {
        let limit = VaultMediaModule.maximumImageByteCount
        guard byteCount <= limit else {
            throw MediaThumbnailError.sourceTooLarge(byteCount: byteCount, limit: limit)
        }
    }

    /// 원본 픽셀 수(가로×세로)가 100MP 제한 안인지 검사합니다.
    /// 곱셈 오버플로는 제한 초과로 취급합니다.
    public static func validatePixelSize(width: Int, height: Int) throws {
        let limit = VaultMediaModule.maximumImagePixelCount
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, width > 0, height > 0, pixelCount <= limit else {
            throw MediaThumbnailError.pixelCountTooLarge(
                pixelCount: overflow ? Int.max : pixelCount,
                limit: limit
            )
        }
    }
}

#if canImport(ImageIO) && canImport(CoreGraphics)
    import CoreGraphics
    import ImageIO

    /// ImageIO 다운샘플링으로 이미지 썸네일(JPEG)을 만드는 생성기입니다.
    ///
    /// 원본 전체를 디코딩하지 않고 `CGImageSourceCreateThumbnailAtIndex`의
    /// 다운샘플링을 사용하므로 큰 사진에서도 메모리 사용이 렌디션 크기에
    /// 비례합니다. 디코딩 전에 48MB/100MP 제한을 검사합니다.
    public enum ThumbnailImageGenerator {
        /// 원본 이미지 데이터에서 긴 변 `maxPixelSize` 이하의 JPEG 썸네일을 만듭니다.
        public static func makeThumbnail(data: Data, maxPixelSize: Int) throws -> Data {
            try ImageThumbnailLimits.validateByteCount(data.count)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) > 0
            else {
                throw MediaThumbnailError.undecodableSource
            }
            if let size = pixelSize(ofSource: source) {
                try ImageThumbnailLimits.validatePixelSize(width: size.width, height: size.height)
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary
            ) else {
                throw MediaThumbnailError.undecodableSource
            }
            return try JPEGEncoder.encode(thumbnail)
        }

        /// 디코딩 없이 원본 이미지의 픽셀 크기를 읽습니다. 읽을 수 없으면 `nil`입니다.
        public static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) > 0
            else { return nil }
            return pixelSize(ofSource: source)
        }

        private static func pixelSize(
            ofSource source: CGImageSource
        ) -> (width: Int, height: Int)? {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
                let width = properties[kCGImagePropertyPixelWidth] as? Int,
                let height = properties[kCGImagePropertyPixelHeight] as? Int
            else { return nil }
            return (width: width, height: height)
        }
    }

    /// CGImage를 JPEG 데이터로 인코딩하는 공용 도우미입니다.
    enum JPEGEncoder {
        static func encode(_ image: CGImage, quality: Double = 0.85) throws -> Data {
            let output = NSMutableData()
            // UTI 문자열을 직접 써 UniformTypeIdentifiers 의존을 피합니다.
            guard let destination = CGImageDestinationCreateWithData(
                output, "public.jpeg" as CFString, 1, nil
            ) else {
                throw MediaThumbnailError.encodingFailed
            }
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality,
            ]
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                throw MediaThumbnailError.encodingFailed
            }
            return output as Data
        }
    }
#endif
