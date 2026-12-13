import Foundation

/// 썸네일 생성 과정에서 사용자에게 보여줄 수 있는 오류입니다.
public enum MediaThumbnailError: Error, Equatable, Sendable {
    /// 원본 데이터가 48MB 제한을 넘었습니다.
    case sourceTooLarge(byteCount: Int, limit: Int)
    /// 원본 픽셀 수가 100MP 제한을 넘었습니다.
    case pixelCountTooLarge(pixelCount: Int, limit: Int)
    /// 이미지 데이터를 해석할 수 없습니다.
    case undecodableSource
    /// 썸네일 인코딩에 실패했습니다.
    case encodingFailed
    /// 동영상에서 프레임을 추출하지 못했습니다.
    case frameExtractionFailed
}

extension MediaThumbnailError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .sourceTooLarge:
            "이미지가 너무 커서 미리보기를 만들 수 없어요."
        case .pixelCountTooLarge:
            "이미지 해상도가 너무 높아 미리보기를 만들 수 없어요."
        case .undecodableSource:
            "이미지를 읽을 수 없어요."
        case .encodingFailed:
            "미리보기를 만들지 못했어요."
        case .frameExtractionFailed:
            "동영상 미리보기를 만들지 못했어요."
        }
    }
}

/// 재생 엔진 경계에서 사용하는 오류입니다.
public enum PlaybackError: Error, Equatable, Sendable {
    /// 해당 형식을 재생할 엔진이 아직 연결되지 않았습니다.
    case engineUnavailable(fileExtension: String)
}

extension PlaybackError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .engineUnavailable:
            "이 형식은 아직 재생할 수 없어요."
        }
    }
}
