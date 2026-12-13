import Foundation
import VaultCore

/// 썸네일 렌디션 단계입니다. 값은 긴 변 기준 최대 픽셀 수입니다.
/// VaultCore의 `ThumbnailRenditionSize`와 1:1로 변환됩니다.
public enum ThumbnailRendition: Int, CaseIterable, Equatable, Sendable {
    case small = 64
    case medium = 256
    case primary = 512
    case largePreview = 1_024

    /// 긴 변 기준 최대 픽셀 수입니다.
    public var maxPixelSize: Int { rawValue }

    /// 최대 픽셀 수에 정확히 맞는 렌디션을 찾습니다. 없으면 `nil`입니다.
    public init?(maxPixelSize: Int) {
        self.init(rawValue: maxPixelSize)
    }

    /// VaultCore 렌디션 타입으로 변환합니다.
    public var coreSize: ThumbnailRenditionSize {
        ThumbnailRenditionSize(rawValue: rawValue) ?? .primary
    }

    /// VaultCore 렌디션 타입에서 변환합니다.
    public init(_ coreSize: ThumbnailRenditionSize) {
        self = ThumbnailRendition(rawValue: coreSize.rawValue) ?? .primary
    }
}

public enum VaultMediaModule {
    public static let appGroupIdentifier = VaultCoreModule.appGroupIdentifier
    /// 썸네일 디코딩을 허용하는 원본 이미지 최대 바이트 수(48MB)입니다.
    public static let maximumImageByteCount = 48 * 1_024 * 1_024
    /// 썸네일 디코딩을 허용하는 원본 이미지 최대 픽셀 수(100MP)입니다.
    public static let maximumImagePixelCount = 100_000_000
    /// 스트리밍 응답을 나눠 보내는 블록 크기(1MB)입니다.
    public static let streamBlockByteCount = 1_024 * 1_024
    /// AVAssetResourceLoader가 가로채는 커스텀 URL 스킴입니다.
    public static let streamURLScheme = "cloudvault-stream"
}
