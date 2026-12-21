import Foundation
import VaultCore

/// 미디어 화면이 바깥 세상과 닿는 지점을 클로저로 주입받는 구조입니다.
///
/// `VaultUI`는 `VaultMedia`에 의존하지 않으므로, 실제 복호화 스트리밍 URL,
/// 썸네일 데이터, 사진 앱 저장은 부모 통합 단계에서 어댑터가 이 클로저들을
/// 채워 넣습니다. 기본값은 목 동작(빈 텍스트/PDF, 썸네일 없음)이라 실제
/// 계정 없이도 화면 흐름을 확인할 수 있습니다. 오류 메시지에 토큰이나
/// Drive 식별자를 넣지 마세요.
public struct MediaActions: Sendable {
    /// 텍스트 파일 내용을 불러옵니다.
    public var loadText: @Sendable (_ item: VaultBrowserItem) async throws -> String
    /// PDF 파일 데이터를 불러옵니다.
    public var loadPDFData: @Sendable (_ item: VaultBrowserItem) async throws -> Data
    /// 동영상·오디오 스트리밍 URL을 돌려줍니다. 준비되지 않았으면 `nil`입니다.
    public var streamURL: @Sendable (_ item: VaultBrowserItem) async throws -> URL?
    /// 지정한 렌디션 크기(px)의 썸네일 데이터를 돌려줍니다. 없으면 `nil`입니다.
    public var thumbnailData: @Sendable (
        _ item: VaultBrowserItem,
        _ renditionPixelSize: Int
    ) async throws -> Data?
    /// 사진·동영상을 사진 앱에 저장합니다. `onProgress`에는 0...1 진행률을 알립니다.
    public var saveToPhotos: @Sendable (
        _ item: VaultBrowserItem,
        _ onProgress: @escaping @Sendable (Double) async -> Void
    ) async throws -> Void
    /// 파일을 기기로 내려받는 전송을 시작합니다(선택). 없으면 버튼을 숨깁니다.
    /// 저장 위치의 표시 이름을 돌려주고, 취소했으면 `nil`을 돌려줍니다.
    public var download: (@Sendable (_ item: VaultBrowserItem) async throws -> String?)?
    /// 공유 시트로 내보낼 원본 파일을 기기에 만듭니다(선택). 없으면 사진·동영상의 공유 버튼을 숨깁니다.
    /// `onProgress`에는 0...1 진행률을 알립니다.
    public var exportFile: (@Sendable (
        _ item: VaultBrowserItem,
        _ onProgress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL)?
    /// 이미 기기에 있는 썸네일 중 가장 선명한 것입니다(선택). 내려받지 않습니다.
    public var cachedThumbnailData: (@Sendable (_ item: VaultBrowserItem) async -> Data?)?
    /// 사진 원본 데이터입니다(선택). GIF 재생과 확대에 씁니다. 너무 크면 `nil`입니다.
    public var originalImageData: (@Sendable (_ item: VaultBrowserItem) async throws -> Data?)?
    /// 재생 중인 동영상과 같은 서버에서 옆 파일(자막)을 읽을 주소입니다(선택). 없으면 바깥 자막을 쓰지 않습니다.
    public var sidecarURL: (@Sendable (
        _ video: VaultBrowserItem,
        _ sidecar: VaultBrowserItem
    ) async -> URL?)?
    /// 공유 시트(`ShareLink`)와 QuickLook에 쓸 로컬 파일 URL을 돌려줍니다.
    ///
    /// `[Any]` 공유 항목은 `Sendable`이 아니라 경계에서 제외하고,
    /// 공유는 이 URL 하나로 표현합니다.
    public var localFileURL: @Sendable (_ item: VaultBrowserItem) async throws -> URL?
    /// 플레이어가 스트림을 열지 못했을 때 앱 계층에 알립니다(진단 로그용).
    /// 오류는 영역과 코드만 넘기고, 파일 이름·식별자는 넘기지 않습니다.
    public var playbackDidFail: @Sendable (
        _ item: VaultBrowserItem,
        _ errorDomain: String,
        _ errorCode: Int
    ) -> Void
    /// 원본 동영상이 있는 폴더의 경량 사본 항목들입니다(선택).
    ///
    /// 사본은 일반 목록에서 숨기므로 재생 화질을 고를 때만 이 경로로 찾습니다.
    /// 비어 있으면 화질 메뉴를 숨기고 원본만 재생합니다.
    public var liteCopyItems: (@Sendable (_ source: VaultBrowserItem) async -> [VaultBrowserItem])?

    public init(
        loadText: @escaping @Sendable (VaultBrowserItem) async throws -> String = { _ in "" },
        loadPDFData: @escaping @Sendable (VaultBrowserItem) async throws -> Data = { _ in Data() },
        streamURL: @escaping @Sendable (VaultBrowserItem) async throws -> URL? = { _ in nil },
        thumbnailData: @escaping @Sendable (VaultBrowserItem, Int) async throws -> Data? = { _, _ in nil },
        saveToPhotos: @escaping @Sendable (
            VaultBrowserItem,
            @escaping @Sendable (Double) async -> Void
        ) async throws -> Void = { _, _ in },
        localFileURL: @escaping @Sendable (VaultBrowserItem) async throws -> URL? = { _ in nil },
        playbackDidFail: @escaping @Sendable (VaultBrowserItem, String, Int) -> Void = { _, _, _ in },
        liteCopyItems: (@Sendable (VaultBrowserItem) async -> [VaultBrowserItem])? = nil
    ) {
        self.loadText = loadText
        self.loadPDFData = loadPDFData
        self.streamURL = streamURL
        self.thumbnailData = thumbnailData
        self.saveToPhotos = saveToPhotos
        self.localFileURL = localFileURL
        self.playbackDidFail = playbackDidFail
        self.liteCopyItems = liteCopyItems
    }
}

/// 어댑터가 사용자에게 그대로 보여줄 한국어 문구를 담아 던지는 오류입니다.
///
/// 뷰 모델은 이 오류를 받으면 일반 문구 대신 `message`를 보여줍니다.
/// 문구에 파일 이름·토큰·Drive 식별자를 넣지 마세요.
public struct MediaActionUserError: Error, Equatable, Sendable {
    public var message: String

    public init(message: String) {
        self.message = message
    }
}

/// 자막·오디오 트랙 선택지입니다. 실제 트랙 목록은 어댑터가 채웁니다.
public struct MediaTrackOption: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public extension MediaViewModel {
    /// 지금 동영상 옆에 있는 자막 파일과 그것을 읽을 주소입니다. 재생을 시작한 뒤에 부릅니다.
    func externalSubtitleURLs() async -> [URL] {
        guard let video = currentItem, let sidecarURL = actions.sidecarURL else {
            return []
        }
        var urls: [URL] = []
        for subtitle in externalSubtitles(for: video) {
            if let url = await sidecarURL(video, subtitle) {
                urls.append(url)
            }
        }
        return urls
    }

    /// 같은 폴더에 있는 이 동영상의 자막 파일입니다.
    func externalSubtitles(for video: VaultBrowserItem) -> [VaultBrowserItem] {
        guard video.kind == .video, actions.sidecarURL != nil else {
            return []
        }
        return items.filter { $0.isSubtitle(for: video) }
    }
}
