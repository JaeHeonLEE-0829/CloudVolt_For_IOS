// swiftlint:disable cyclomatic_complexity
import Foundation

/// 확장자에서 콘텐츠 타입을 찾는 순수 매핑입니다.
///
/// AVFoundation의 `contentInformationRequest.contentType`은 MIME이 아니라
/// UTI 문자열을 받으므로 두 매핑을 분리해 둡니다. 루프백 프록시는 MIME을,
/// 리소스 로더 델리게이트는 UTI를 사용합니다.
public enum MediaContentTypes {
    /// 확장자를 소문자·점 제거 형태로 정규화합니다.
    public static func normalizedExtension(_ fileExtension: String) -> String {
        var ext = fileExtension.lowercased()
        while ext.hasPrefix(".") { ext.removeFirst() }
        return ext
    }

    /// 파일 이름에서 확장자를 뽑아 정규화합니다. 확장자가 없으면 빈 문자열입니다.
    public static func fileExtension(ofFileName fileName: String) -> String {
        guard let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else {
            return ""
        }
        return normalizedExtension(String(fileName[fileName.index(after: dot)...]))
    }

    /// 루프백 프록시 응답의 `Content-Type`에 쓸 MIME 타입입니다.
    public static func mimeType(forExtension fileExtension: String) -> String {
        switch normalizedExtension(fileExtension) {
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "mkv": "video/x-matroska"
        case "avi": "video/x-msvideo"
        case "wmv": "video/x-ms-wmv"
        case "flv": "video/x-flv"
        case "webm": "video/webm"
        case "mp3": "audio/mpeg"
        case "m4a", "aac": "audio/mp4"
        case "wav": "audio/wav"
        case "flac": "audio/flac"
        case "ogg", "oga": "audio/ogg"
        case "jpg", "jpeg", "jfif", "jpe", "jfi", "pjpeg", "pjp": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "heic": "image/heic"
        case "heif": "image/heif"
        case "webp": "image/webp"
        case "pdf": "application/pdf"
        case "txt": "text/plain; charset=utf-8"
        default: "application/octet-stream"
        }
    }

    /// AVFoundation 콘텐츠 정보에 쓸 UTI 문자열입니다.
    public static func uti(forExtension fileExtension: String) -> String {
        switch normalizedExtension(fileExtension) {
        case "mp4": "public.mpeg-4"
        case "m4v": "com.apple.m4v-video"
        case "mov": "com.apple.quicktime-movie"
        case "mp3": "public.mp3"
        case "m4a": "public.mpeg-4-audio"
        case "aac": "public.aac-audio"
        case "wav": "com.microsoft.waveform-audio"
        case "aif", "aiff": "public.aiff-audio"
        case "jpg", "jpeg", "jfif", "jpe", "jfi", "pjpeg", "pjp": "public.jpeg"
        case "png": "public.png"
        case "gif": "com.compuserve.gif"
        case "heic": "public.heic"
        case "heif": "public.heif"
        case "pdf": "com.adobe.pdf"
        default: "public.data"
        }
    }
}

// swiftlint:enable cyclomatic_complexity
