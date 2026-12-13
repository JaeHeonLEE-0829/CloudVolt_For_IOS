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
    /// 썸네일용 루프백 프록시 서버가 제시간에 준비되지 않았습니다.
    case streamServerUnavailable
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
        case .streamServerUnavailable:
            "동영상 미리보기 서버를 시작하지 못했어요."
        }
    }
}

/// 블록 캐시 경계에서 사용하는 오류입니다.
public enum MediaStreamError: Error, Equatable, Sendable {
    /// 공급자가 요청 구간보다 짧은 데이터를 돌려줬습니다.
    case incompleteBlock
    /// 공급자가 음수 파일 크기를 돌려줬습니다.
    case invalidPlainSize
}

extension MediaStreamError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .incompleteBlock, .invalidPlainSize:
            "동영상 데이터를 읽지 못했어요."
        }
    }
}

/// 재생 캐시 저장소에서 사용자에게 보여줄 수 있는 오류입니다.
/// 경로·항목 ID는 메시지에 포함하지 않습니다.
public enum PlaybackCacheError: Error, Equatable, Sendable {
    /// 캐시 폴더를 만들거나 열 수 없습니다.
    case directoryUnavailable
    /// 캐시 파일을 쓰지 못했습니다.
    case writeFailed
    /// 항목 하나가 캐시 최대 용량보다 큽니다.
    case entryTooLarge
    /// 기기 여유 공간이 부족합니다.
    case insufficientFreeSpace
}

extension PlaybackCacheError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .directoryUnavailable:
            "재생 캐시 저장 위치를 열 수 없어요."
        case .writeFailed:
            "재생 캐시에 저장하지 못했어요."
        case .entryTooLarge:
            "파일이 재생 캐시 최대 용량보다 커서 저장할 수 없어요."
        case .insufficientFreeSpace:
            "기기 여유 공간이 부족해 재생 캐시에 저장할 수 없어요."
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
