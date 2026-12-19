// swiftlint:disable type_body_length cyclomatic_complexity
import Foundation
import Observation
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
    /// 사진·동영상을 사진 앱에 저장합니다.
    public var saveToPhotos: @Sendable (_ item: VaultBrowserItem) async throws -> Void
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

    public init(
        loadText: @escaping @Sendable (VaultBrowserItem) async throws -> String = { _ in "" },
        loadPDFData: @escaping @Sendable (VaultBrowserItem) async throws -> Data = { _ in Data() },
        streamURL: @escaping @Sendable (VaultBrowserItem) async throws -> URL? = { _ in nil },
        thumbnailData: @escaping @Sendable (VaultBrowserItem, Int) async throws -> Data? = { _, _ in nil },
        saveToPhotos: @escaping @Sendable (VaultBrowserItem) async throws -> Void = { _ in },
        localFileURL: @escaping @Sendable (VaultBrowserItem) async throws -> URL? = { _ in nil },
        playbackDidFail: @escaping @Sendable (VaultBrowserItem, String, Int) -> Void = { _, _, _ in }
    ) {
        self.loadText = loadText
        self.loadPDFData = loadPDFData
        self.streamURL = streamURL
        self.thumbnailData = thumbnailData
        self.saveToPhotos = saveToPhotos
        self.localFileURL = localFileURL
        self.playbackDidFail = playbackDidFail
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

/// 미디어 뷰어 뷰 모델입니다. 갤러리 이동·재생 설정·이어보기 상태 전이는
/// VaultCore 타입이 맡고, 실제 `AVPlayer` 연동은 뷰 경계에서 합니다.
///
/// 이 파일은 SwiftUI를 import하지 않습니다(Observation/Foundation/VaultCore만).
@MainActor
@Observable
public final class MediaViewModel {
    /// 현재 폴더에서 볼 수 있는 항목만 추린 목록입니다.
    public private(set) var items: [VaultBrowserItem] = []
    /// 갤러리 이동 상태입니다.
    public private(set) var gallery = GalleryNavigationState(itemIDs: [])
    /// 동영상·오디오 재생 중 여부입니다.
    public private(set) var isPlaying = false
    /// 현재 재생 위치(초)입니다.
    public private(set) var position: TimeInterval = 0
    /// 명시적 시크 횟수입니다. 뷰가 실제 플레이어 시크 시점을 구분할 때 씁니다.
    public private(set) var seekCount = 0
    /// 전체 길이(초)입니다. 플레이어가 알려주기 전에는 0입니다.
    /// 길이가 처음 정해지면 이어보기 위치를 적용합니다.
    public var duration: TimeInterval = 0 {
        didSet {
            if oldValue <= 0, duration > 0 {
                restoreResumePosition()
            }
        }
    }

    /// 재생 속도·자막·오디오 설정입니다.
    public private(set) var preferences = PlaybackPreferences()
    /// 화면을 누르고 있는 동안 잠깐 빠르게 재생하는 중인지 여부입니다.
    public private(set) var isRateBoosted = false
    /// 사진·동영상 뷰어의 위쪽 막대와 재생 단추를 숨겼는지 여부입니다.
    public var hidesChrome = false
    /// 재생 설정 창을 띄워 둔 동안 `true`입니다. 그동안은 막대와 재생 단추를 저절로 숨기지 않습니다.
    public var isChromePinned = false
    /// 뷰어를 동영상으로 열었는지 여부입니다. 동영상 뷰어에는 확대 전환을 붙이지 않는 데 씁니다.
    public private(set) var opensOnVideo = false
    /// 동영상을 작은 화면으로 내려 보고 있는 동안 `true`입니다. 뷰어는 닫혀도 재생 상태는 남깁니다.
    public private(set) var isMiniPlayer = false
    /// 작은 화면을 눌러 다시 크게 열어 달라고 한 횟수입니다. 루트 화면이 이 값이 바뀌면 뷰어를 엽니다.
    public private(set) var expandRequestCount = 0
    /// 동영상 화면을 쓸어서 닫아 달라고 한 횟수입니다. 뷰어가 이 값이 바뀌면 닫습니다.
    public private(set) var closeRequestCount = 0
    /// 이어보기 위치 저장소입니다.
    public private(set) var resumeStore = PlaybackResumeStore()
    /// 사용자에게 그대로 보여줄 수 있는 한국어 오류입니다.
    public internal(set) var errorMessage: String?
    /// 현재 항목 내용을 불러오는 중인지 여부입니다.
    public private(set) var isLoading = false
    /// 사진 앱에 저장하는 중인지 여부입니다. 큰 동영상은 몇 분이 걸릴 수 있습니다.
    public internal(set) var isSavingToPhotos = false
    /// 공유할 원본 파일을 만드는 중인지 여부입니다.
    public internal(set) var isPreparingShare = false
    /// 공유할 파일을 만든 정도(0...1)입니다.
    public internal(set) var shareProgress: Double = 0
    /// 텍스트 뷰어 내용입니다.
    public private(set) var textContent: String?
    /// PDF 뷰어 데이터입니다.
    public private(set) var pdfData: Data?
    /// 현재 항목의 스트리밍 URL입니다. 목에서는 `nil`입니다.
    public private(set) var currentStreamURL: URL?
    /// 현재 사진의 썸네일/미리보기 데이터입니다.
    public private(set) var currentThumbnailData: Data?
    /// 선택 가능한 자막 트랙입니다. 비어 있으면 "없음"만 보여줍니다.
    public var subtitleOptions: [MediaTrackOption] = []
    /// 선택 가능한 오디오 트랙입니다. 비어 있으면 기본 트랙만 보여줍니다.
    public var audioOptions: [MediaTrackOption] = []

    @ObservationIgnored
    let actions: MediaActions
    /// 음악은 뷰어를 닫아도 계속 재생하도록 따로 둡니다.
    public let music: MusicPlayer
    /// 끝났을 때 할 일과 화면 크기를 기억해 둘 곳입니다. 없으면 기억하지 않습니다.
    @ObservationIgnored
    private let defaults: UserDefaults?

    private static let preferencesKey = "media.playbackPreferences"

    public init(
        actions: MediaActions = .mock,
        preferences: PlaybackPreferences = PlaybackPreferences(),
        resumeStore: PlaybackResumeStore = PlaybackResumeStore(),
        subtitleOptions: [MediaTrackOption] = [],
        audioOptions: [MediaTrackOption] = [],
        defaults: UserDefaults? = nil
    ) {
        self.actions = actions
        music = MusicPlayer(actions: actions)
        self.preferences = preferences
        self.resumeStore = resumeStore
        self.subtitleOptions = subtitleOptions
        self.audioOptions = audioOptions
        self.defaults = defaults
        // 배속은 앱을 다시 열면 보통 속도로 돌아가도록 되살리지 않습니다.
        if let data = defaults?.data(forKey: Self.preferencesKey),
           let saved = try? JSONDecoder().decode(PlaybackPreferences.self, from: data)
        {
            self.preferences.endBehavior = saved.endBehavior
            self.preferences.scaleMode = saved.scaleMode
            self.preferences.subtitleSize = saved.subtitleSize
        }
    }

    // MARK: - 현재 항목

    /// 갤러리가 가리키는 현재 항목입니다.
    public var currentItem: VaultBrowserItem? {
        guard let currentID = gallery.currentID else {
            return nil
        }
        return items.first { $0.id == currentID }
    }

    /// 이전 항목으로 갈 수 있는지 여부입니다.
    public var canGoPrevious: Bool {
        gallery.canGoPrevious
    }

    /// 다음 항목으로 갈 수 있는지 여부입니다.
    public var canGoNext: Bool {
        gallery.canGoNext
    }

    /// 현재 항목이 동영상·오디오처럼 재생 가능한지 여부입니다.
    public var isPlayable: Bool {
        guard let kind = currentItem?.kind else {
            return false
        }
        return kind == .video || kind == .audio
    }

    /// 재생 진행률(0...1)입니다. 길이를 모르면 0입니다.
    public var progress: Double {
        guard duration > 0 else {
            return 0
        }
        return min(1, max(0, position / duration))
    }

    /// 뷰어에서 바로 열 수 있는 종류인지 여부입니다.
    ///
    /// 폴더·압축·프로그램·일반 파일은 갤러리 목록에서 제외합니다. 단,
    /// 그런 항목을 직접 열면 QuickLook 경계 뷰로 보여줄 수 있게
    /// `open(item:in:)`이 그 항목 하나만 목록에 남깁니다.
    public nonisolated static func isViewable(_ item: VaultBrowserItem) -> Bool {
        guard !item.isDirectory else {
            return false
        }
        switch item.kind {
        case .image, .video, .audio, .document, .text:
            return true
        case .folder, .archive, .app, .unknown:
            return false
        }
    }

    /// 항목이 PDF 문서인지 여부입니다.
    public nonisolated static func isPDF(_ item: VaultBrowserItem) -> Bool {
        item.kind == .document
            && (item.name as NSString).pathExtension.lowercased() == "pdf"
    }

    // MARK: - 열기 / 이동 / 닫기

    /// 항목을 엽니다. `siblings`에서는 볼 수 있는 미디어만 추려 갤러리를 만듭니다.
    ///
    /// 내용 불러오기는 뷰가 `.task(id:)`로 `loadCurrentContent()`를 호출해
    /// 수행하므로, 이 메서드는 상태 전이만 합니다.
    public func open(item: VaultBrowserItem, in siblings: [VaultBrowserItem]) {
        saveResume()
        isMiniPlayer = false
        opensOnVideo = item.kind == .video
        var viewable = siblings.filter(Self.isViewable)
        if !viewable.contains(where: { $0.id == item.id }) {
            // 직접 연 항목이 필터에 걸리면(일반 파일 등) 그 항목만 보여줍니다.
            viewable = [item]
        }
        items = viewable
        gallery = GalleryNavigationState(
            itemIDs: viewable.map(\.id),
            startingAtID: item.id
        )
        resetPlaybackState()
        restoreResumePosition()
    }

    /// 다음 항목으로 이동합니다. 끝에 닿으면 아무것도 하지 않습니다.
    public func next() {
        guard gallery.canGoNext else {
            return
        }
        saveResume()
        gallery.goNext()
        resetPlaybackState()
        restoreResumePosition()
    }

    /// 이전 항목으로 이동합니다. 처음에 닿으면 아무것도 하지 않습니다.
    public func previous() {
        guard gallery.canGoPrevious else {
            return
        }
        saveResume()
        gallery.goPrevious()
        resetPlaybackState()
        restoreResumePosition()
    }

    /// 지정한 항목으로 바로 이동합니다(갤러리 스와이프 동기화용).
    public func goTo(itemID: String) {
        guard gallery.currentID != itemID,
              items.contains(where: { $0.id == itemID })
        else {
            return
        }
        saveResume()
        gallery.goTo(id: itemID)
        resetPlaybackState()
        restoreResumePosition()
    }

    /// 뷰어를 닫고 상태를 비웁니다. 이어보기 위치는 먼저 저장합니다.
    public func close() {
        saveResume()
        isMiniPlayer = false
        items = []
        gallery = GalleryNavigationState(itemIDs: [])
        resetPlaybackState()
        errorMessage = nil
    }

    private func resetPlaybackState() {
        isRateBoosted = false
        isChromePinned = false
        // 사진은 넘겨도 숨긴 채로 두고, 동영상은 재생 단추가 보이도록 다시 꺼냅니다.
        if currentItem?.kind != .image {
            hidesChrome = false
        }
        isPlaying = false
        position = 0
        duration = 0
        textContent = nil
        pdfData = nil
        currentStreamURL = nil
        currentThumbnailData = nil
    }

    /// 길이를 알게 된 시점에 이어보기 위치를 적용합니다.
    ///
    /// VaultCore 이어보기 규칙(5초 미만·끝 10초 이내 제외)은 길이를 알아야
    /// 판단할 수 있어, 열 때는 적용하지 않고 `duration`이 정해질 때 적용합니다.
    private func restoreResumePosition() {
        guard isPlayable, let currentItem, duration > 0, position == 0 else {
            return
        }
        if let saved = resumeStore.resumePosition(itemID: currentItem.id, duration: duration) {
            position = saved
        }
    }

    // MARK: - 내용 불러오기

    /// 현재 항목 종류에 맞는 내용을 액션 경계로 불러옵니다.
    public func loadCurrentContent() async {
        guard let item = currentItem else {
            return
        }
        isLoading = true
        errorMessage = nil
        defer {
            if currentItem?.id == item.id {
                isLoading = false
            }
        }
        do {
            switch item.kind {
            case .text:
                let text = try await actions.loadText(item)
                guard currentItem?.id == item.id else { return }
                textContent = text
            case .document where Self.isPDF(item):
                let data = try await actions.loadPDFData(item)
                guard currentItem?.id == item.id else { return }
                pdfData = data
            case .video, .audio:
                let url = try await actions.streamURL(item)
                guard currentItem?.id == item.id else { return }
                currentStreamURL = url
            case .image:
                // 갤러리 큰 미리보기 렌디션(1024px)입니다.
                let data = try await actions.thumbnailData(item, ThumbnailRenditionSize.largePreview.pixelSize)
                guard currentItem?.id == item.id else { return }
                currentThumbnailData = data
            case .folder, .document, .archive, .app, .unknown:
                break
            }
        } catch is CancellationError {
            return
        } catch {
            guard currentItem?.id == item.id else { return }
            errorMessage = Self.userMessage(
                for: error,
                fallback: "내용을 불러오지 못했어요. 연결을 확인하고 다시 시도해 주세요."
            )
        }
    }

    /// 갤러리 페이지가 자기 썸네일을 따로 불러올 때 씁니다.
    public func thumbnailData(
        for item: VaultBrowserItem,
        renditionPixelSize: Int = ThumbnailRenditionSize.largePreview.pixelSize
    ) async -> Data? {
        try? await actions.thumbnailData(item, renditionPixelSize)
    }

    /// 목록에서 본 썸네일입니다. 큰 미리보기가 올 때까지 먼저 보여 줍니다.
    func cachedThumbnailData(for item: VaultBrowserItem) async -> Data? {
        await actions.cachedThumbnailData?(item)
    }

    /// 사진을 보는 동안 앞뒤 장을 미리 받아 넘기자마자 보이게 합니다. 동영상은 앞부분도 받습니다.
    ///
    /// 동영상을 볼 때는 지금 재생이 느려지지 않도록 받지 않습니다.
    public func preloadNeighbors() async {
        guard currentItem?.kind == .image else { return }
        await withTaskGroup(of: Void.self) { group in
            for offset in [1, -1, 2] where items.indices.contains(gallery.index + offset) {
                let item = items[gallery.index + offset]
                if item.kind == .image || item.kind == .video {
                    group.addTask { _ = await self.thumbnailData(for: item) }
                }
            }
        }
    }

    /// 사진 원본을 불러옵니다. 실패하면 이미 보이는 미리보기를 그대로 둡니다.
    func originalImageData(for item: VaultBrowserItem) async -> Data? {
        try? await actions.originalImageData?(item)
    }

    /// 공유 시트와 QuickLook에 쓸 로컬 파일 URL을 불러옵니다.
    public func localFileURL() async -> URL? {
        guard let item = currentItem else {
            return nil
        }
        do {
            return try await actions.localFileURL(item)
        } catch is CancellationError {
            return nil
        } catch {
            errorMessage = Self.userMessage(
                for: error,
                fallback: "공유할 파일을 준비하지 못했어요. 잠시 후 다시 시도해 주세요."
            )
            return nil
        }
    }

    public var canDownload: Bool {
        actions.download != nil
    }

    /// 현재 파일 내려받기를 시작합니다. 시작했을 때만 저장 위치를 돌려줍니다.
    public func downloadCurrentItem() async -> String? {
        guard let item = currentItem, let download = actions.download else {
            return nil
        }
        do {
            return try await download(item)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "내려받기를 시작하지 못했어요. 잠시 후 다시 시도해 주세요."
            return nil
        }
    }

    /// 어댑터가 문구를 지정한 오류면 그 문구를, 아니면 일반 문구를 씁니다.
    static func userMessage(for error: Error, fallback: String) -> String {
        (error as? MediaActionUserError)?.message ?? fallback
    }

    /// 뷰어를 닫아 달라고 합니다. 플레이어 화면에서 아래로 쓸었을 때 부릅니다.
    public func requestClose() {
        closeRequestCount += 1
    }

    /// 뷰어를 닫고 동영상을 작은 화면으로 이어 봅니다. 동영상이 아니면 그냥 닫습니다.
    public func minimize() {
        if currentItem?.kind == .video {
            saveResume()
            isChromePinned = false
            isMiniPlayer = true
        }
        closeRequestCount += 1
    }

    /// 작은 화면을 다시 뷰어로 키웁니다.
    public func expand() {
        guard isMiniPlayer else {
            return
        }
        isMiniPlayer = false
        expandRequestCount += 1
    }

    /// 오류 배너를 닫습니다.
    public func dismissError() {
        errorMessage = nil
    }

    // MARK: - 재생 제어

    /// 재생과 일시정지를 오갑니다. 끝까지 재생했으면 처음부터 재생합니다.
    public func togglePlay() {
        guard isPlayable else {
            return
        }
        if isPlaying {
            isPlaying = false
            saveResume()
        } else {
            if duration > 0, position >= duration {
                position = 0
            }
            isPlaying = true
        }
    }

    /// 지정한 위치(초)로 이동합니다. 길이를 알면 그 범위 안으로 제한합니다.
    public func seek(to seconds: TimeInterval) {
        guard isPlayable else {
            return
        }
        if duration > 0 {
            position = min(duration, max(0, seconds))
        } else {
            position = max(0, seconds)
        }
        seekCount += 1
    }

    /// 목 재생 타이머 한 틱입니다. 스트리밍 URL이 있으면 실제 플레이어가
    /// `syncPlaybackPosition(_:)`으로 위치를 알려주므로 이 틱은 쉬어 갑니다.
    public func tick(elapsed: TimeInterval) {
        guard isPlaying, isPlayable, elapsed > 0, currentStreamURL == nil else {
            return
        }
        position += elapsed * preferences.rate
        if duration > 0, position >= duration {
            position = duration
            isPlaying = false
            saveResume()
        }
    }

    /// 실제 플레이어가 알려 준 재생 위치를 반영합니다.
    ///
    /// `seekCount`는 올리지 않아, 뷰가 이 동기화를 사용자의 시크로 보고
    /// 플레이어를 다시 시크하지 않습니다. 끝에 닿으면 재생을 멈춥니다.
    public func syncPlaybackPosition(_ seconds: TimeInterval) {
        guard isPlayable, seconds.isFinite, seconds >= 0 else {
            return
        }
        if duration > 0, seconds >= duration - Self.playbackEndTolerance {
            position = duration
            if isPlaying {
                playbackDidEnd()
            }
        } else {
            position = seconds
        }
    }

    /// 끝까지 재생했을 때 설정에 따라 멈추거나, 되풀이하거나, 폴더의 다음 동영상으로 넘어갑니다.
    private func playbackDidEnd() {
        let behavior = currentItem?.kind == .video ? preferences.endBehavior : .stop
        let nextVideoID = items.dropFirst(gallery.index + 1).first { $0.kind == .video }?.id
        if behavior == .repeatOne {
            seek(to: 0)
        } else if behavior == .playNext, let nextVideoID {
            goTo(itemID: nextVideoID)
        } else {
            isPlaying = false
            saveResume()
        }
    }

    /// 플레이어가 스트림을 열지 못했을 때 뷰가 호출합니다. 재생을 멈추고
    /// 오류 문구를 보여준 뒤, 앱 계층에 오류 영역과 코드를 알립니다.
    public func reportPlaybackFailure(errorDomain: String, errorCode: Int) {
        guard let item = currentItem else {
            return
        }
        isPlaying = false
        errorMessage = "이 파일을 재생하지 못했어요. 형식이 지원되지 않거나 연결이 끊겼을 수 있어요."
        actions.playbackDidFail(item, errorDomain, errorCode)
    }

    /// 플레이어 시간이 길이에 이만큼(초) 가까워지면 끝까지 재생한 것으로 봅니다.
    private static let playbackEndTolerance: TimeInterval = 0.25

    /// 재생 속도를 바꿉니다. 지원 범위 제한은 VaultCore가 맡습니다.
    public func setRate(_ rate: Double) {
        preferences.setRate(rate)
    }

    /// 지금 동영상 옆에 있는 자막 파일과 그것을 읽을 주소입니다. 재생을 시작한 뒤에 부릅니다.
    public func externalSubtitleURLs() async -> [URL] {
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
    public func externalSubtitles(for video: VaultBrowserItem) -> [VaultBrowserItem] {
        guard video.kind == .video, actions.sidecarURL != nil else {
            return []
        }
        return items.filter { $0.isSubtitle(for: video) }
    }

    /// 플레이어에 실제로 넣을 속도입니다. 화면을 누르고 있으면 2배(이미 2배면 3배)로 올립니다.
    public var effectiveRate: Double {
        isRateBoosted ? max(2, preferences.rate * 1.5) : preferences.rate
    }

    /// 화면을 누르고 있는 동안 빠르게 재생합니다.
    public func setRateBoosted(_ isBoosted: Bool) {
        isRateBoosted = isBoosted && isPlaying
    }

    /// 동영상이 끝났을 때 할 일을 고릅니다.
    public func setEndBehavior(_ behavior: PlaybackEndBehavior) {
        preferences.endBehavior = behavior
        savePreferences()
    }

    /// 동영상을 화면에 맞추는 방법을 고릅니다.
    public func setScaleMode(_ mode: VideoScaleMode) {
        preferences.scaleMode = mode
        savePreferences()
    }

    /// 자막 글자 크기를 고릅니다.
    public func setSubtitleSize(_ size: SubtitleSize) {
        preferences.subtitleSize = size
        savePreferences()
    }

    private func savePreferences() {
        defaults?.set(try? JSONEncoder().encode(preferences), forKey: Self.preferencesKey)
    }

    /// 자막 트랙을 고릅니다. `nil`이면 자막을 끕니다.
    public func selectSubtitle(trackID: String?) {
        preferences.subtitleTrackID = trackID
    }

    /// 오디오 트랙을 고릅니다. `nil`이면 기본 트랙을 씁니다.
    public func selectAudio(trackID: String?) {
        preferences.audioTrackID = trackID
    }

    /// 현재 재생 위치를 이어보기 저장소에 남깁니다.
    ///
    /// 길이를 모르는 상태(목 플레이어 등)에서는 저장하지 않습니다.
    /// VaultCore 규칙상 길이 0으로 저장하면 기존 기록이 지워지기 때문입니다.
    public func saveResume() {
        guard isPlayable, let currentItem, duration > 0 else {
            return
        }
        resumeStore.save(itemID: currentItem.id, position: position, duration: duration)
    }

    // MARK: - 표시 도우미

    /// 초를 `1:23` 또는 `1:02:03` 형태로 바꿉니다.
    public nonisolated static func timeText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

// swiftlint:enable type_body_length cyclomatic_complexity
