// swiftlint:disable type_body_length cyclomatic_complexity file_length
import Foundation
import Observation
import VaultCore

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
    /// 사진을 확대해 보고 있는지 여부입니다. 확대 중에는 위쪽 막대 쓸기를 사진 이동에 맡깁니다.
    public internal(set) var isPhotoZoomed = false
    /// 재생 설정 창을 띄워 둔 동안 `true`입니다. 그동안은 막대와 재생 단추를 저절로 숨기지 않습니다.
    public var isChromePinned = false
    /// 파일 정보 시트를 띄워 둔 동안 `true`입니다. 그동안은 막대를 저절로 숨기거나 쓸어 바꾸지 않습니다.
    public internal(set) var isInfoSheetPresented = false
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
    /// 사진 앱에 저장하는 동안의 진행률(0...1)입니다.
    public internal(set) var saveProgress: Double = 0
    /// 사진 앱 저장이 끝난 결과입니다. 새 저장을 시작하면 비워지고, 끝나면 바뀝니다.
    public internal(set) var saveOutcome: PhotoSaveOutcome?
    /// 공유할 원본 파일을 만드는 중인지 여부입니다.
    public internal(set) var isPreparingShare = false
    /// 공유할 파일을 만든 정도(0...1)입니다.
    public internal(set) var shareProgress: Double = 0
    /// 텍스트 뷰어 내용입니다.
    public private(set) var textContent: String?
    /// PDF 뷰어 데이터입니다.
    public private(set) var pdfData: Data?
    /// 현재 항목의 스트리밍 URL입니다. 목에서는 `nil`입니다.
    ///
    /// 주소가 바뀌면(화질 변경·다시 불러오기) 재생 세대를 올려 이전 플레이어의 콜백을 무효화합니다.
    public private(set) var currentStreamURL: URL? {
        didSet {
            if oldValue != currentStreamURL {
                playbackSession.renew()
            }
        }
    }

    /// 재생 세션 세대입니다. 항목이 바뀌거나 스트림·세션을 다시 묶을 때마다 세대가 올라
    /// 이전 플레이어·PiP 콜백이 지금 뷰 모델 상태를 건드리지 못하게 합니다.
    public private(set) var playbackSession = PlaybackSessionGuard()
    /// 갤러리 `TabView` 선택 값 문입니다. 실제 손가락 페이지 쓸기가 있을 때만 항목을 바꿉니다.
    public private(set) var gallerySwipeGate = GallerySwipeGate()
    /// 플레이어가 소리를 끈 상태인지 여부입니다. 화면(뷰어↔작은 화면)을 오가도 유지됩니다.
    public private(set) var isMuted = false
    /// 사용자 요청이나 자동 자가 복구로 플레이어를 완전히 다시 묶은 횟수입니다.
    public private(set) var recoveryCount = 0
    /// 자동 자가 복구(위치 재동기화 포함)가 일어난 횟수입니다.
    public private(set) var selfHealCount = 0
    /// 마지막으로 복구한 이유입니다.
    public private(set) var lastRecoveryReason: PlaybackRecoveryReason?
    /// 복구가 일어났을 때 잠깐 보여 줄 안내 문구입니다.
    public private(set) var recoveryNotice: String?
    /// 지금 재생 중인 화질입니다. 유효한 경량 사본이 있으면 기본으로 그 사본을 고릅니다.
    public internal(set) var quality: PlaybackQuality = .original
    /// 지금 항목에서 고를 수 있는 화질입니다. 원본은 항상 들어가고 유효한 사본 화질만 더합니다.
    public internal(set) var availableQualities: [PlaybackQuality] = [.original]
    /// 파일별로 마지막에 고른 화질과 폴더별 기본 화질 정책입니다.
    ///
    /// `UserDefaults`가 있으면 기기에 저장해 앱을 다시 열어도 유지합니다.
    public internal(set) var qualityPolicyStore = PlaybackQualityPolicyStore()
    /// 시스템 플레이어가 영상 트랙을 그리지 못해 대체 재생기로 여는 동영상 항목 ID입니다.
    ///
    /// 한 번 판별한 항목은 기억해 두어, 다시 열 때 판별을 건너뛰고 바로 대체 재생기로 엽니다.
    public private(set) var fallbackItemIDs: Set<String> = []
    /// 현재 사진의 썸네일/미리보기 데이터입니다.
    public private(set) var currentThumbnailData: Data?
    /// 선택 가능한 자막 트랙입니다. 비어 있으면 "없음"만 보여줍니다.
    public var subtitleOptions: [MediaTrackOption] = []
    /// 선택 가능한 오디오 트랙입니다. 비어 있으면 기본 트랙만 보여줍니다.
    public var audioOptions: [MediaTrackOption] = []

    @ObservationIgnored
    let actions: MediaActions
    /// 화질별로 찾아 둔 경량 사본 항목입니다.
    @ObservationIgnored
    var companionItems: [PlaybackQuality: VaultBrowserItem] = [:]
    /// 이 항목의 사본 목록을 이미 찾았는지 기억하는 항목 ID입니다.
    @ObservationIgnored
    var qualitiesLoadedItemID: String?
    /// 음악은 뷰어를 닫아도 계속 재생하도록 따로 둡니다.
    public let music: MusicPlayer
    /// 현재 동영상·오디오를 재생하는 하나뿐인 플레이어 엔진입니다.
    ///
    /// 뷰어 화면과 작은 화면이 각자 만들지 않고 이 하나를 함께 씁니다. 화면을 오갈 때
    /// `AVPlayer`를 새로 만들지 않아 재버퍼링·검은 화면·타임라인 0 초기화가 없습니다.
    let streamPlayer: MediaStreamPlayer
    /// 진행 중인 사진 앱 저장 작업입니다. 취소할 때 씁니다.
    @ObservationIgnored
    var saveTask: Task<Void, Never>?
    /// 끝났을 때 할 일과 화면 크기를 기억해 둘 곳입니다. 없으면 기억하지 않습니다.
    @ObservationIgnored
    let defaults: UserDefaults?
    /// 지금 스트림을 재생하는 주인 플레이어입니다. 화면을 오갈 때 실제 위치를 정확히 옮겨 적습니다.
    @ObservationIgnored
    weak var playbackDriver: MediaStreamPlayer?
    /// 지금 스트림 주소를 발급받은 재생 대상(항목·화질) ID입니다. 같은 대상이면 주소를 다시 만들지 않습니다.
    @ObservationIgnored
    var loadedStreamTargetID: String?
    /// 새 항목을 열었을 때 처음 한 번만 자동으로 재생하도록 남겨 둔 표시입니다.
    @ObservationIgnored
    private var autoPlayPending = false

    static let preferencesKey = "media.playbackPreferences"
    static let qualityPolicyKey = "media.qualityPolicy"

    public init(
        actions: MediaActions = .mock,
        preferences: PlaybackPreferences = PlaybackPreferences(),
        resumeStore: PlaybackResumeStore = PlaybackResumeStore(),
        subtitleOptions: [MediaTrackOption] = [],
        audioOptions: [MediaTrackOption] = [],
        defaults: UserDefaults? = nil
    ) {
        self.actions = actions
        streamPlayer = MediaStreamPlayer()
        music = MusicPlayer(actions: actions)
        self.preferences = preferences
        self.resumeStore = resumeStore
        self.subtitleOptions = subtitleOptions
        self.audioOptions = audioOptions
        self.defaults = defaults
        // 배속은 앱을 다시 열면 보통 속도로 돌아가도록 되살리지 않습니다.
        let stored = defaults?.data(forKey: Self.preferencesKey)
        if let saved = stored.flatMap({ try? JSONDecoder().decode(PlaybackPreferences.self, from: $0) }) {
            self.preferences.endBehavior = saved.endBehavior
            self.preferences.scaleMode = saved.scaleMode
            self.preferences.subtitleSize = saved.subtitleSize
            self.preferences.pipSafeMode = saved.pipSafeMode
            self.preferences.volume = saved.volume
        }
        // 파일별로 기억한 화질과 폴더별 화질 정책을 되살립니다.
        let storedPolicy = defaults?.data(forKey: Self.qualityPolicyKey)
        if let saved = storedPolicy.flatMap({ try? PlaybackQualityPolicyStore.decoded(from: $0) }) {
            qualityPolicyStore = saved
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

    /// 갤러리 `TabView`가 선택 값을 바꿨을 때 부릅니다.
    ///
    /// 사용자가 실제로 손가락으로 페이지를 쓴 뒤 그 방향의 이웃 페이지로 갔을 때만
    /// 항목을 바꿉니다. 작은 화면으로 내리거나 화면이 사라지는 순간 `TabView`가 사용자
    /// 쓸기 없이 선택 값을 이웃 페이지로 되돌려 쓰는 값은 여기서 버립니다.
    @discardableResult
    public func gallerySelectionChanged(to itemID: String, now: Date = Date()) -> Bool {
        guard !isMiniPlayer, let currentID = gallery.currentID, currentID != itemID else {
            return false
        }
        let pageIDs = galleryPageIDs
        guard let currentIndex = pageIDs.firstIndex(of: currentID),
              let targetIndex = pageIDs.firstIndex(of: itemID),
              gallerySwipeGate.consume(targetIndex: targetIndex, currentIndex: currentIndex, now: now)
        else {
            return false
        }
        goTo(itemID: itemID)
        return true
    }

    /// 갤러리 페이지를 사용자가 손가락으로 가로로 쓸었을 때 부릅니다.
    ///
    /// 지금 페이지의 바로 이웃(방향에 맞는 쪽)으로만 옮기고, 작은 화면에서는 아무 일도 하지 않습니다.
    /// `PhotoGalleryView`는 현재 페이지 하나만 마운트하므로 항목을 바꾸는 길은 이 함수와
    /// 이전/다음 단추·끝에서 다음 영상 재생뿐입니다.
    @discardableResult
    public func swipeGallery(_ direction: GallerySwipeDirection) -> Bool {
        guard !isMiniPlayer, let currentID = gallery.currentID else {
            return false
        }
        let pageIDs = galleryPageIDs
        guard let currentIndex = pageIDs.firstIndex(of: currentID) else {
            return false
        }
        let targetIndex = direction == .next ? currentIndex + 1 : currentIndex - 1
        guard pageIDs.indices.contains(targetIndex) else {
            return false
        }
        goTo(itemID: pageIDs[targetIndex])
        return true
    }

    /// 페이지 넘김 스크롤 뷰에서 손가락으로 페이지를 쓴 방향을 받아 문을 엽니다.
    ///
    /// 1.0.16부터 갤러리는 `TabView(.page)`를 쓰지 않고 `swipeGallery(_:)`로 직접 옮기므로,
    /// 이 문은 선택 값을 받아들이는 예전 경로와 그 시험을 위해 남겨 둡니다.
    public func armGallerySwipe(_ direction: GallerySwipeDirection, now: Date = Date()) {
        guard !isMiniPlayer, isPhotoOrVideoGallery else {
            return
        }
        gallerySwipeGate.arm(direction, at: now)
    }

    /// 지금 갤러리의 사진·동영상 페이지 ID 목록입니다(`PhotoGalleryView`의 페이지 순서와 같습니다).
    public var galleryPageIDs: [String] {
        items.filter { $0.kind == .image || $0.kind == .video }.map(\.id)
    }

    /// 지금 항목이 사진·동영상 갤러리 페이지인지 여부입니다.
    private var isPhotoOrVideoGallery: Bool {
        guard let kind = currentItem?.kind else {
            return false
        }
        return kind == .image || kind == .video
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

    /// 화질을 바꿀 때 새 스트림 주소로 교체합니다(`MediaViewModel+Quality`가 씁니다).
    func replaceStreamURL(_ url: URL?) {
        currentStreamURL = url
    }

    /// 사진 확대 상태를 기록합니다. 확대 중에는 위쪽 막대 쓸기를 받지 않습니다.
    public func setPhotoZoomed(_ zoomed: Bool) {
        isPhotoZoomed = zoomed
    }

    private func resetPlaybackState() {
        // 항목을 바꾸거나 뷰어를 닫으면 이전 영상의 플레이어를 즉시 멈추고 놓습니다.
        // 같은 항목을 화면만 옮길 때(작은 화면↔뷰어)는 이 함수를 부르지 않으므로
        // 플레이어가 그대로 이어져 타임라인이 유지됩니다.
        streamPlayer.teardown()
        isRateBoosted = false
        isChromePinned = false
        isInfoSheetPresented = false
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
        isPhotoZoomed = false
        quality = .original
        availableQualities = [.original]
        companionItems = [:]
        qualitiesLoadedItemID = nil
        loadedStreamTargetID = nil
        isMuted = false
        gallerySwipeGate.clear()
        // 새로 연 동영상·소리는 기본 앱처럼 한 번 자동으로 재생합니다.
        // 화면(뷰어↔작은 화면)을 오갈 때는 다시 켜지 않습니다.
        autoPlayPending = currentItem?.kind == .video || currentItem?.kind == .audio
        // 항목이 바뀌었거나 뷰어가 닫혔으니 이전 세션의 플레이어·PiP·시간 콜백을 모두 무효로 만듭니다.
        if let currentItemID = currentItem?.id {
            playbackSession.begin(itemID: currentItemID)
        } else {
            playbackSession.invalidate()
        }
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
                if item.kind == .video {
                    await loadAvailableQualities(for: item)
                    guard currentItem?.id == item.id else { return }
                }
                let target = playbackItem(for: quality, source: item)
                let requestedQuality = quality
                // 같은 항목·화질의 스트림이 이미 열려 있으면 주소를 다시 만들지 않습니다.
                // 작은 화면·PiP에서 뷰어로 돌아올 때 스트림 서버를 바꿔 재생을 끊지 않고,
                // 이미 재생 중인 플레이어의 타임라인을 그대로 이어 갑니다.
                if currentStreamURL != nil, loadedStreamTargetID == target.id {
                    return
                }
                let url = try await actions.streamURL(target)
                guard currentItem?.id == item.id, quality == requestedQuality else { return }
                loadedStreamTargetID = target.id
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
        gallerySwipeGate.clear()
        closeRequestCount += 1
    }

    /// 뷰어를 닫고 동영상을 작은 화면으로 이어 봅니다. 동영상이 아니면 그냥 닫습니다.
    public func minimize() {
        if currentItem?.kind == .video {
            saveResume()
            isChromePinned = false
            isMiniPlayer = true
        }
        // 작은 화면으로 내려가는 순간 닫히는 갤러리에서 오는 늦은 선택 값 변화를 받지 않습니다.
        gallerySwipeGate.clear()
        closeRequestCount += 1
    }

    /// 작은 화면을 다시 뷰어로 키웁니다.
    public func expand() {
        guard isMiniPlayer else {
            return
        }
        isMiniPlayer = false
        gallerySwipeGate.clear()
        expandRequestCount += 1
    }

    /// 오류 배너를 닫습니다.
    public func dismissError() {
        errorMessage = nil
    }

    /// 새로 연 항목을 처음 한 번만 자동으로 재생하도록 남긴 표시를 가져갑니다.
    /// 화면(뷰어↔작은 화면)을 오갈 때는 이미 소비되어 있으므로 다시 재생을 켜지 않습니다.
    public func consumeAutoPlay() -> Bool {
        guard autoPlayPending else {
            return false
        }
        autoPlayPending = false
        return true
    }

    // MARK: - 재생 주인(단일 진실 원천)

    /// 지금 재생 세션의 시간·상태를 뷰 모델에 알려 줄 수 있는 주인 플레이어인지 여부입니다.
    func isPlaybackDriver(_ player: MediaStreamPlayer) -> Bool {
        playbackDriver === player
    }

    /// 새 플레이어가 이 재생 세션의 주인이 됩니다.
    ///
    /// 이전 주인은 실제 재생 위치와 재생 여부를 남기고 소리만 멈춘 채 물러납니다.
    /// 작은 화면과 뷰어를 오갈 때 타임라인이 정확히 이어집니다.
    func claimPlaybackDriver(_ player: MediaStreamPlayer) {
        if let previous = playbackDriver, previous !== player {
            previous.handOffAndStandDown()
        }
        playbackDriver = player
    }

    /// 주인 자리를 놓습니다.
    func releasePlaybackDriver(_ player: MediaStreamPlayer) {
        if playbackDriver === player {
            playbackDriver = nil
        }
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

    /// 플레이어가 직접 바꾼 재생 여부를 반영합니다(화면 속 화면 창의 재생·일시정지 단추 등).
    ///
    /// `seekCount`를 올리지 않아 뷰가 플레이어를 다시 옮기지 않습니다.
    /// 멈추면 그 위치를 이어보기 기록으로 남깁니다.
    public func syncPlaybackState(isPlaying: Bool) {
        guard isPlayable, self.isPlaying != isPlaying else {
            return
        }
        self.isPlaying = isPlaying
        if !isPlaying {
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

    /// 지금 유효한 재생 세션 토큰입니다.
    public var playbackToken: PlaybackSessionToken? {
        playbackSession.currentToken
    }

    /// 현재 세션 토큰이 맞을 때만 플레이어 위치를 반영합니다.
    ///
    /// 항목을 넘긴 뒤 도착한 이전 플레이어의 시간·PiP 복귀 값은 `false`로 거절됩니다.
    @discardableResult
    public func syncPlaybackPosition(_ seconds: TimeInterval, token: PlaybackSessionToken) -> Bool {
        guard playbackSession.isCurrent(token) else {
            return false
        }
        syncPlaybackPosition(seconds)
        return true
    }

    /// 현재 세션 토큰이 맞을 때만 플레이어의 재생 여부를 반영합니다.
    @discardableResult
    public func syncPlaybackState(isPlaying: Bool, token: PlaybackSessionToken) -> Bool {
        guard playbackSession.isCurrent(token) else {
            return false
        }
        syncPlaybackState(isPlaying: isPlaying)
        return true
    }

    /// 화면(뷰어↔작은 화면)을 넘길 때 실제 플레이어의 위치를 정확히 옮겨 적습니다.
    /// 끝에 닿았더라도 다음 영상으로 넘기는 처리는 하지 않습니다.
    @discardableResult
    public func handoffPosition(_ seconds: TimeInterval, token: PlaybackSessionToken) -> Bool {
        guard playbackSession.isCurrent(token), isPlayable, seconds.isFinite, seconds >= 0 else {
            return false
        }
        position = PlaybackHealthEvaluator.clampedPosition(seconds, duration: duration)
        return true
    }

    /// 플레이어가 읽은 길이를 현재 세션일 때만 반영합니다.
    @discardableResult
    public func reportDuration(_ seconds: TimeInterval, token: PlaybackSessionToken) -> Bool {
        guard playbackSession.isCurrent(token), seconds.isFinite, seconds > 0 else {
            return false
        }
        duration = seconds
        return true
    }

    /// 플레이어가 스트림을 열지 못했을 때 현재 세션일 때만 오류를 알립니다.
    @discardableResult
    public func reportPlaybackFailure(
        errorDomain: String,
        errorCode: Int,
        token: PlaybackSessionToken
    ) -> Bool {
        guard playbackSession.isCurrent(token) else {
            return false
        }
        reportPlaybackFailure(errorDomain: errorDomain, errorCode: errorCode)
        return true
    }

    /// 대체 재생기로 넘겨야 한다는 판단을 현재 세션일 때만 기록합니다.
    @discardableResult
    public func useFallbackPlayback(for itemID: String, token: PlaybackSessionToken) -> Bool {
        guard playbackSession.isCurrent(token, itemID: itemID) else {
            return false
        }
        useFallbackPlayback(for: itemID)
        return true
    }

    // MARK: - 플랜 B: 재생 문제 복구

    /// 사용자용 "재생 문제 복구 (재동기화)"입니다.
    ///
    /// 현재 항목과 재생 위치·재생 여부는 그대로 두고, 재생 세대를 새로 열어 플레이어와 PiP 세션을
    /// 완전히 새로 묶습니다. 이전 플레이어·PiP의 늦은 콜백은 모두 무효가 되고, 뷰는 새 세대를 보고
    /// `AVPlayerLayer`에 플레이어를 다시 연결합니다. 스트림 주소가 비어 있으면 다시 불러옵니다.
    @discardableResult
    public func recoverPlayback(reason: PlaybackRecoveryReason = .userRequested) -> PlaybackSessionToken? {
        guard isPlayable else {
            return nil
        }
        clampCurrentPosition()
        recoveryCount += 1
        if reason != .userRequested {
            selfHealCount += 1
        }
        lastRecoveryReason = reason
        recoveryNotice = reason == .userRequested ? "재생을 다시 맞췄어요" : "재생 문제를 자동으로 복구했어요"
        let token = playbackSession.renew()
        if currentStreamURL == nil {
            Task { [weak self] in
                await self?.loadCurrentContent()
            }
        }
        return token
    }

    /// 가벼운 자가 복구: 잘못된 재생을 멈추고 신뢰하는 위치로 다시 맞춥니다(플레이어 재생성 없음).
    @discardableResult
    public func resyncPlayback(
        to position: TimeInterval,
        reason: PlaybackRecoveryReason,
        token: PlaybackSessionToken
    ) -> Bool {
        guard playbackSession.isCurrent(token), isPlayable else {
            return false
        }
        let target = PlaybackHealthEvaluator.clampedPosition(position, duration: duration)
        self.position = target
        selfHealCount += 1
        lastRecoveryReason = reason
        recoveryNotice = "재생 위치를 다시 맞췄어요"
        return true
    }

    /// 자가 복구 판정이 플레이어를 완전히 새로 묶기로 하면 부릅니다(세대 갱신 + 뷰 재바인딩).
    @discardableResult
    public func rebindPlayback(
        reason: PlaybackRecoveryReason,
        token: PlaybackSessionToken
    ) -> PlaybackSessionToken? {
        guard playbackSession.isCurrent(token), isPlayable else {
            return nil
        }
        return recoverPlayback(reason: reason)
    }

    /// PiP 안전 모드에서 PiP가 끝난 뒤 플레이어를 깨끗하게 다시 묶기 위해 새 세대만 엽니다.
    @discardableResult
    public func renewPlaybackSessionForSafeMode() -> PlaybackSessionToken? {
        guard isPlayable else {
            return nil
        }
        clampCurrentPosition()
        return playbackSession.renew()
    }

    /// 복구 안내 문구를 닫습니다.
    public func dismissRecoveryNotice() {
        recoveryNotice = nil
    }

    private func clampCurrentPosition() {
        position = PlaybackHealthEvaluator.clampedPosition(position, duration: duration)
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

    /// 이 동영상이 시스템 플레이어로는 영상이 나오지 않아 대체 재생기로 열어야 하는지 여부입니다.
    ///
    /// 확장자가 `.mp4`여도 영상 코덱이 시스템 디코더에 없으면 소리만 나오므로,
    /// 뷰가 실제 재생 전에 판별해 이 값을 기록합니다.
    public func requiresFallbackPlayback(for item: VaultBrowserItem) -> Bool {
        item.kind == .video && fallbackItemIDs.contains(item.id)
    }

    /// 시스템 플레이어가 이 동영상의 영상 트랙을 그리지 못한다고 알려 왔을 때 기록합니다.
    /// 동영상 항목이 아니거나 지금 목록에 없으면 기록하지 않습니다.
    public func useFallbackPlayback(for itemID: String) {
        guard let item = items.first(where: { $0.id == itemID }), item.kind == .video else {
            return
        }
        fallbackItemIDs.insert(itemID)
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

    /// 화면 속 화면(PiP) 안전 모드를 켜고 끕니다.
    ///
    /// 자동 PiP와 주기적 외부 재생 추적을 끄고, PiP가 끝날 때마다 플레이어를 깨끗하게 다시 묶습니다.
    public func setPiPSafeMode(_ enabled: Bool) {
        preferences.pipSafeMode = enabled
        savePreferences()
    }

    /// 자막 글자 크기를 고릅니다.
    public func setSubtitleSize(_ size: SubtitleSize) {
        preferences.subtitleSize = size
        savePreferences()
    }

    /// 플레이어 소리 크기(0...1)입니다. 기기 시스템 음량과 별개로 이 플레이어에만 적용됩니다.
    public var volume: Double {
        preferences.volume
    }

    /// 플레이어 소리 크기를 바꿉니다. 볼륨을 올리면 음소거도 풀립니다.
    ///
    /// `persist`가 `false`이면 지금 플레이어에만 반영하고 저장은 손을 뗀 뒤(`persist: true`)로 미룹니다.
    public func setVolume(_ newVolume: Double, persist: Bool = true) {
        let clamped = PlaybackPreferences.clampedVolume(newVolume)
        guard clamped != preferences.volume else {
            if persist {
                savePreferences()
            }
            return
        }
        preferences.setVolume(clamped)
        if clamped > 0, isMuted {
            isMuted = false
        }
        if persist {
            savePreferences()
        }
    }

    /// 손을 뗀 볼륨을 설정에 저장합니다.
    public func commitVolume() {
        savePreferences()
    }

    /// 소리를 끄거나 켭니다.
    public func toggleMute() {
        isMuted.toggle()
    }

    /// 소리 끔 상태를 정합니다.
    public func setMuted(_ muted: Bool) {
        isMuted = muted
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
