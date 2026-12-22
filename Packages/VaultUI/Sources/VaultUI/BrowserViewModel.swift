import Foundation
import Observation
import VaultCore

/// 탐색기 탭입니다. iPhone 4탭과 iPad 사이드바가 공유합니다.
public enum BrowserTab: String, CaseIterable, Equatable, Sendable {
    case vault
    case favorites
    case transfers
    case search
    case more

    public var koreanTitle: String {
        switch self {
        case .vault: "보관함"
        case .favorites: "즐겨찾기"
        case .transfers: "전송"
        case .search: "검색"
        case .more: "더보기"
        }
    }

    public var systemImage: String {
        switch self {
        case .vault: "folder"
        case .favorites: "star"
        case .transfers: "arrow.up.arrow.down"
        case .search: "magnifyingglass"
        case .more: "ellipsis"
        }
    }
}

/// 실제 Drive 작업 경계입니다. 기본값은 목 데이터만 바꿉니다.
///
/// 실계정 연동은 어댑터가 이 클로저들을 채울 때 완성됩니다. 오류 메시지에
/// 토큰이나 Drive 식별자를 넣지 마세요. `isLiveDataSource`가 `false`이면
/// 화면은 샘플 데이터임을 배너로 표시합니다.
public struct BrowserActions: Sendable {
    /// 실제 보관함 항목 전체 목록입니다. `nil`을 돌려주면 현재 목록을
    /// 유지합니다(실목록 원본이 없는 미리보기·테스트용).
    public var loadItems: @Sendable () async throws -> [VaultBrowserItem]?
    /// 폴더 하나의 직속 항목만 바로 불러옵니다(선택).
    ///
    /// 있으면 화면은 보관함 전체를 읽지 않고 연 폴더만 불러옵니다.
    /// `folderID`는 폴더 항목의 식별자이며, 루트이거나 아직 모르면 `nil`입니다.
    public var loadFolderItems: (
        @Sendable (_ folderID: String?, _ path: String) async throws -> [VaultBrowserItem]
    )?
    /// 아직 열지 않은 폴더의 미리보기 항목입니다(기기 색인에서 찾습니다).
    public var folderPreviewItems: @Sendable (_ folderPath: String) async -> [VaultBrowserItem] = { _ in [] }
    /// 고른 항목의 하위까지 더한 합계입니다(기기 색인에서 셉니다). 없으면 `nil`입니다.
    public var selectionSummary: @Sendable (_ itemIDs: [String]) async -> BrowserSelectionSummary? = { _ in nil }
    /// 폴더 하위의 파일 수입니다(기기 색인에서 셉니다). 색인이 아직 없으면 `nil`입니다.
    public var fileCount: @Sendable (_ folderPath: String) async -> Int? = { _ in nil }
    /// Google 저장 공간 사용량입니다(선택). 없으면 첫 화면의 상태 카드를 숨깁니다.
    public var storageUsage: (@Sendable () async throws -> VaultStorageUsage?)?
    /// 식별자로 찾은 항목들입니다(기기 색인에서 찾습니다). 색인이 아직 없으면 `nil`입니다.
    public var itemsByID: @Sendable (_ itemIDs: [String]) async -> [VaultBrowserItem]? = { _ in nil }
    /// 숨긴 파일을 볼 때 본인인지 확인합니다. 연결하지 않으면 열리지 않습니다.
    public var authenticate: @Sendable (_ reason: String) async throws -> Bool = { _ in false }
    /// 항목을 기기로 내려받는 전송을 시작합니다(선택). 없으면 메뉴를 숨깁니다.
    /// 저장 위치의 표시 이름을 돌려주고, 위치 선택을 취소했으면 `nil`을 돌려줍니다.
    public var download: (@Sendable (_ items: [VaultBrowserItem]) async throws -> String?)?
    /// 기기의 파일이나 사진을 골라 보관함 폴더로 올립니다(선택). 없으면 메뉴를 숨깁니다.
    public var upload: (@Sendable (_ source: UploadSource, _ folderPath: String) async throws -> Void)?
    /// 무결성 검사입니다(선택). 없으면 메뉴를 숨깁니다.
    public var integrity: IntegrityVerifyActions?
    /// 압축 파일을 풀어 같은 폴더에 올립니다(선택). 없으면 메뉴를 숨깁니다.
    public var archiveExtract: ArchiveExtractActions?
    /// 실제 보관함에 연결된 액션인지 여부입니다.
    public var isLiveDataSource: Bool
    public var createFolder: @Sendable (_ name: String, _ parentPath: String) async throws -> VaultBrowserItem
    public var rename: @Sendable (_ item: VaultBrowserItem, _ newName: String) async throws -> VaultBrowserItem
    public var move: @Sendable (_ items: [VaultBrowserItem], _ destinationPath: String, _ policy: MoveConflictPolicy) async throws -> Void
    /// 복사입니다. 충돌 정책은 이동과 같은 규칙(둘 다 유지/병합)입니다.
    public var copy: @Sendable (_ items: [VaultBrowserItem], _ destinationPath: String, _ policy: MoveConflictPolicy) async throws -> Void
    public var trash: @Sendable (_ items: [VaultBrowserItem]) async throws -> Void
    /// 폴더 타일·호버 미리보기용 썸네일 데이터입니다. 없으면 `nil`이며
    /// 화면은 종류 아이콘으로 폴백합니다. 어댑터가 VaultMedia를 연결합니다.
    public var thumbnailData: @Sendable (
        _ item: VaultBrowserItem,
        _ renditionPixelSize: Int
    ) async throws -> Data?
    /// 최근 다운로드 위치를 파일 앱 등에서 바로 엽니다. 열었으면 `true`입니다.
    public var openDownloadLocation: @Sendable (_ record: RecentDownloadRecord) async -> Bool

    public init(
        loadItems: @escaping @Sendable () async throws -> [VaultBrowserItem]? = { nil },
        isLiveDataSource: Bool = false,
        createFolder: @escaping @Sendable (String, String) async throws -> VaultBrowserItem,
        rename: @escaping @Sendable (VaultBrowserItem, String) async throws -> VaultBrowserItem,
        move: @escaping @Sendable ([VaultBrowserItem], String, MoveConflictPolicy) async throws -> Void,
        copy: @escaping @Sendable ([VaultBrowserItem], String, MoveConflictPolicy) async throws -> Void = { _, _, _ in },
        trash: @escaping @Sendable ([VaultBrowserItem]) async throws -> Void,
        thumbnailData: @escaping @Sendable (VaultBrowserItem, Int) async throws -> Data? = { _, _ in nil },
        openDownloadLocation: @escaping @Sendable (RecentDownloadRecord) async -> Bool = { _ in false }
    ) {
        self.loadItems = loadItems
        self.isLiveDataSource = isLiveDataSource
        self.createFolder = createFolder
        self.rename = rename
        self.move = move
        self.copy = copy
        self.trash = trash
        self.thumbnailData = thumbnailData
        self.openDownloadLocation = openDownloadLocation
    }

    /// 목 액션입니다. 네트워크 없이 화면 흐름만 검증합니다.
    public static var mock: BrowserActions {
        BrowserActions(
            createFolder: { name, parentPath in
                VaultBrowserItem(
                    id: "mock-\(UUID().uuidString)",
                    name: name,
                    isDirectory: true,
                    modifiedAt: Date(),
                    path: VaultPath.appending(name, to: parentPath)
                )
            },
            rename: { item, newName in
                var renamed = item
                renamed.name = newName
                renamed.path = VaultPath.appending(newName, to: VaultPath.parent(of: item.path))
                return renamed
            },
            move: { _, _, _ in },
            trash: { _ in }
        )
    }
}

/// 사용자의 충돌 해결 선택을 기다리는 이동/복사 요청입니다.
///
/// 자동 덮어쓰기 선택지는 없습니다. `둘 다 유지`와 `폴더 병합`
/// 두 계획의 미리보기를 함께 들고 있어 다이얼로그가 결과를
/// 그대로 보여줄 수 있습니다.
public struct PendingMoveConflict: Equatable, Identifiable, Sendable {
    public var operation: VaultJobOperation
    public var items: [VaultBrowserItem]
    public var destinationPath: String
    /// `둘 다 유지` 계획입니다. 충돌 항목은 `이름 (1).ext`가 됩니다.
    public var keepBothPlan: [MovePlanEntry]
    /// `폴더 병합` 계획입니다. 파일 충돌은 둘 다 유지로 떨어집니다.
    public var mergePlan: [MovePlanEntry]

    public var id: String {
        operation.rawValue + "|" + destinationPath + "|" + items.map(\.id).joined(separator: ",")
    }

    public init(
        operation: VaultJobOperation,
        items: [VaultBrowserItem],
        destinationPath: String,
        keepBothPlan: [MovePlanEntry],
        mergePlan: [MovePlanEntry]
    ) {
        self.operation = operation
        self.items = items
        self.destinationPath = destinationPath
        self.keepBothPlan = keepBothPlan
        self.mergePlan = mergePlan
    }

    /// 충돌이 있는 항목만 추린 계획입니다.
    public var conflictEntries: [MovePlanEntry] {
        keepBothPlan.filter(\.isConflict)
    }

    /// 폴더끼리 병합할 수 있는 충돌이 있는지 여부입니다.
    public var hasFolderMerge: Bool {
        mergePlan.contains { entry in
            if case .mergeIntoFolder = entry.action {
                return true
            }
            return false
        }
    }

    public var destinationTitle: String {
        VaultPath.lastComponent(of: destinationPath)
    }
}

/// 보관함 탐색기 뷰 모델입니다. 정렬·분류·충돌·Undo 로직은 VaultCore가 맡습니다.
@MainActor
@Observable
public final class BrowserViewModel {
    public internal(set) var allItems: [VaultBrowserItem] = [] {
        didSet { listingCache = BrowserListingCache() }
    }

    /// `allItems`에서 계산한 폴더별 목록입니다. 화면을 다시 그릴 때마다
    /// 보관함 전체를 훑지 않게 합니다(이슈 #12).
    @ObservationIgnored
    var listingCache = BrowserListingCache()
    public internal(set) var history = BrowserNavigationHistory()
    /// 직전에 보던 폴더입니다. 위쪽 폴더로 돌아왔을 때 지나온 하위 폴더를 찾는 데 씁니다.
    private var previousPath = VaultPath.root
    /// 보기·정렬·분류 설정입니다. 바꿀 때마다 기기 로컬에 저장해
    /// 앱 재시작 후에도 유지합니다(이슈 #27).
    public var preferences = BrowserDisplayPreferences() {
        didSet { preferences.saveToStorage(if: persistsPreferences) }
    }

    public var selection = BrowserSelection()
    /// 삭제 확인을 기다리는 항목입니다(이슈 #24). 비어 있지 않으면 화면이
    /// 확인 창을 띄우고, 확인해야만 삭제 요청이 만들어집니다.
    public internal(set) var deleteConfirmationItems: [VaultBrowserItem] = []
    /// 바꿀 때마다 기기 로컬에 저장해 앱 재시작 후에도 유지합니다.
    public internal(set) var favorites = FavoritesEngine() {
        didSet { favorites.saveToStorage(if: persistsPreferences) }
    }

    /// 이 기기에서 숨긴 파일과 폴더입니다(키는 항목 ID).
    public internal(set) var hiddenItems: [String: VaultBrowserItem] = [:] {
        didSet {
            listingCache = BrowserListingCache()
            saveHiddenItems()
        }
    }

    /// 즐겨찾기 화면의 보기·정렬·분류 설정입니다. 보관함과 따로 기억합니다.
    public var favoritePreferences = BrowserDisplayPreferences() {
        didSet { favoritePreferences.saveToStorage(if: persistsPreferences, key: Self.favoritePreferencesKey) }
    }

    static let favoritePreferencesKey = "browser.favoritePreferences"

    /// 검색 결과의 보기·정렬·분류 설정입니다. 보관함과 따로 기억합니다.
    public var searchPreferences = BrowserDisplayPreferences() {
        didSet { searchPreferences.saveToStorage(if: persistsPreferences, key: Self.searchPreferencesKey) }
    }

    /// 등록한 항목의 지금 정보입니다(키는 항목 ID).
    public internal(set) var favoriteItems: [String: VaultBrowserItem] = [:]
    /// 보관함에서 찾을 수 없는 항목의 ID입니다. 색인이 없으면 비워 둡니다.
    public internal(set) var missingFavoriteIDs: Set<String> = []
    public internal(set) var favoritesErrorMessage: String?

    public internal(set) var pendingDeletions = PendingDeletionManager()
    /// 삭제를 되돌릴 수 있는 시간입니다. 설정에서 바꾸면 기기에 저장합니다.
    public var deleteUndoDuration: DeleteUndoDuration = .default {
        didSet { deleteUndoDuration.saveToStorage(if: persistsPreferences) }
    }

    public internal(set) var errorMessage: String?
    /// 내려받기를 시작했다는 안내 문구입니다.
    public internal(set) var downloadNotice: String?
    public internal(set) var isPreparingUpload = false
    /// 내려받을 위치를 고르거나 폴더 안의 파일을 확인하는 중인지 여부입니다.
    public internal(set) var isPreparingDownload = false
    /// 실제 보관함 목록을 불러오는 중인지 여부입니다.
    public internal(set) var isLoadingItems = false
    /// 실제 보관함 목록을 한 번이라도 성공적으로 불러왔는지 여부입니다.
    public internal(set) var hasLoadedLiveItems = false
    /// 폴더별 바로 불러오기 상태입니다(키는 폴더 경로).
    public internal(set) var folderLoadStates: [String: BrowserFolderLoadState] = [:]
    /// 잠깐의 문제로 실패한 폴더를 저절로 다시 불러온 횟수와 그 간격입니다.
    @ObservationIgnored
    var automaticReloadCounts: [String: Int] = [:]
    @ObservationIgnored
    var automaticReloadDelays: [Duration] = [.seconds(5), .seconds(20), .seconds(60)]
    /// 즐겨찾기가 깨져 있어 되살렸다는 안내입니다. 앱을 켤 때 한 번 알립니다.
    public let recoveryNotice: String?
    /// 로컬 이름 색인 기준 시각입니다. 속성 시트가 함께 표시합니다.
    public internal(set) var indexAsOf: Date?
    /// 항목별 최근 다운로드 위치 기록입니다. 기기 로컬 메타데이터입니다.
    public internal(set) var downloadRecords: [String: RecentDownloadRecord] = [:]
    /// 충돌 해결 다이얼로그를 기다리는 이동/복사 요청입니다.
    public internal(set) var pendingMoveConflict: PendingMoveConflict?
    /// 진행 중이거나 멈춰 있는 대량 이동/복사 작업입니다.
    public internal(set) var moveJob: VaultJob?
    /// 호버 미리보기 크기(px)입니다. 200~1000 범위로 제한합니다.
    public var hoverPreviewSize: Double = 400 {
        didSet {
            // @Observable 매크로에서는 didSet 안 자기 대입이 다시
            // didSet을 부르므로, 값이 실제로 바뀔 때만 대입합니다.
            let clamped = min(1_000, max(200, hoverPreviewSize))
            if clamped != hoverPreviewSize {
                hoverPreviewSize = clamped
            }
        }
    }

    @ObservationIgnored
    let actions: BrowserActions
    /// 화면을 닫아도 검사가 이어지도록 여기서 들고 있습니다.
    public let integrity: IntegrityVerifyViewModel?
    @ObservationIgnored
    let clock: any BrowserClock
    @ObservationIgnored
    var expiryTask: Task<Void, Never>?
    /// 곧 보일 사진의 썸네일을 미리 만드는 작업입니다(키는 항목 ID).
    @ObservationIgnored
    var thumbnailPrefetches: [String: Task<Void, Never>] = [:]
    @ObservationIgnored
    var moveJobTask: Task<Void, Never>?
    /// 러너가 정리 중일 때 들어온 재개 요청입니다. 러너 종료 후
    /// 이어서 다시 시작해 재개가 유실되지 않게 합니다.
    @ObservationIgnored
    var moveJobResumeRequested = false
    /// 드래그 선택 시작 시점의 선택 스냅샷입니다.
    @ObservationIgnored
    var dragSelectionBase: Set<String>?
    /// 보기 설정과 즐겨찾기를 기기에 저장·복원할지 여부입니다. 실제 앱만 켜고,
    /// 테스트·미리보기는 끕니다(테스트끼리 저장값이 섞이지 않게).
    let persistsPreferences: Bool

    public init(
        items: [VaultBrowserItem] = BrowserViewModel.mockItems,
        preferences: BrowserDisplayPreferences? = nil,
        favorites: FavoritesEngine? = nil,
        deleteUndoDuration: DeleteUndoDuration? = nil,
        indexAsOf: Date? = nil,
        downloadRecords: [RecentDownloadRecord] = [],
        actions: BrowserActions = .mock,
        clock: any BrowserClock = SystemBrowserClock(),
        persistsPreferences: Bool = false
    ) {
        allItems = items
        history = BrowserNavigationHistory()
        self.persistsPreferences = persistsPreferences
        // 명시 값이 없으면 저장된 설정을 복원합니다(이슈 #27).
        self.preferences = preferences ?? .restoredFromStorage(if: persistsPreferences)
        let stored = FavoritesEngine.restoredFromStorage(if: persistsPreferences)
        self.favorites = favorites ?? stored.value ?? FavoritesEngine()
        recoveryNotice = stored.wasDamaged ? "저장된 즐겨찾기가 깨져 있어 마지막으로 잘 열렸던 상태로 되돌렸어요." : nil
        hiddenItems = Self.restoredHiddenItems(if: persistsPreferences)
        favoritePreferences = .restoredFromStorage(if: persistsPreferences, key: Self.favoritePreferencesKey)
        searchPreferences = .restoredFromStorage(if: persistsPreferences, key: Self.searchPreferencesKey)
        pendingDeletions = PendingDeletionManager()
        self.deleteUndoDuration = deleteUndoDuration ?? .restoredFromStorage(if: persistsPreferences)
        self.indexAsOf = indexAsOf
        self.downloadRecords = Dictionary(
            downloadRecords.map { ($0.itemID, $0) },
            uniquingKeysWith: { _, last in last }
        )
        pendingMoveConflict = nil
        moveJob = nil
        hoverPreviewSize = 400
        self.actions = actions
        integrity = actions.integrity.map { IntegrityVerifyViewModel(actions: $0) }
        self.clock = clock
    }

    // MARK: - 현재 폴더

    public var currentPath: String {
        history.currentPath
    }

    // MARK: - 이동

    public func open(_ item: VaultBrowserItem) {
        guard item.isDirectory else {
            selection = BrowserSelection(selectedIDs: [item.id], isSelectionMode: selection.isSelectionMode)
            return
        }
        saveCurrentViewState(anchor: item.id)
        history.navigate(to: item.path)
        restoreViewState()
    }

    /// 폴더로 돌아왔을 때 보여 줄 항목입니다. 들어갔던 폴더이거나 선택했던 항목입니다.
    public var scrollAnchorItemID: String? {
        history.current.scrollAnchorItemID
            ?? selection.selectedIDs.sorted().first
            ?? currentItems.first { $0.isDirectory && (previousPath + "/").hasPrefix($0.path + "/") }?.id
    }

    public func navigate(to path: String) {
        saveCurrentViewState()
        history.navigate(to: path)
        restoreViewState()
    }

    public func goBack() {
        saveCurrentViewState()
        _ = history.goBack()
        restoreViewState()
    }

    public func goForward() {
        saveCurrentViewState()
        _ = history.goForward()
        restoreViewState()
    }

    public func goUp() {
        saveCurrentViewState()
        history.goUp()
        restoreViewState()
    }

    public func goHome() {
        saveCurrentViewState()
        history.goHome()
        restoreViewState()
    }

    private func saveCurrentViewState(anchor: String? = nil) {
        previousPath = currentPath
        history.updateCurrent(
            scrollAnchorItemID: anchor ?? selection.selectedIDs.sorted().first,
            selectedItemIDs: selection.selectedIDs
        )
    }

    private func restoreViewState() {
        let existingIDs = Set(currentItems.map(\.id))
        selection.selectedIDsForRestore(history.current.selectedItemIDs.intersection(existingIDs))
    }

    // MARK: - 선택

    public func toggleSelection(_ item: VaultBrowserItem) {
        if !selection.isSelectionMode {
            selection.isSelectionMode = true
        }
        selection.toggle(item.id)
    }

    /// `items`를 넘기면 화면에 보이는 것만 고릅니다.
    public func selectAllCurrent(_ items: [VaultBrowserItem]? = nil) {
        selection.isSelectionMode = true
        selection.selectAll((items ?? currentItems).map(\.id))
    }

    public func endSelection() {
        dragSelectionBase = nil
        selection.endSelectionMode()
    }

    /// 드래그 선택을 시작합니다. 시작 시점 선택을 기준으로 겹치는
    /// 항목이 실시간으로 더해집니다.
    public func beginDragSelection() {
        if !selection.isSelectionMode {
            selection.isSelectionMode = true
        }
        dragSelectionBase = selection.selectedIDs
    }

    /// 드래그 사각형과 겹치는 항목으로 선택을 실시간 갱신합니다.
    public func updateDragSelection(
        frames: [BrowserItemFrame],
        dragRect: BrowserSelectionRect
    ) {
        if dragSelectionBase == nil {
            beginDragSelection()
        }
        let visibleIDs = Set(currentItems.map(\.id))
        let resolved = DragSelectionResolver.selectedIDs(
            frames: frames,
            dragRect: dragRect,
            baseSelectedIDs: dragSelectionBase ?? []
        )
        selection.replaceSelection(with: resolved.intersection(visibleIDs.union(dragSelectionBase ?? [])))
    }

    /// 드래그 선택을 마칩니다. 선택 모드는 그대로 유지됩니다.
    public func endDragSelection() {
        dragSelectionBase = nil
    }

    public nonisolated static var mockItems: [VaultBrowserItem] {
        let now = Date()
        return [
            VaultBrowserItem(id: "mock-photo", name: "사진", isDirectory: true, modifiedAt: now, path: "/사진"),
            VaultBrowserItem(id: "mock-doc", name: "문서", isDirectory: true, modifiedAt: now, path: "/문서"),
            VaultBrowserItem(
                id: "mock-trip",
                name: "여행 사진.jpg",
                isDirectory: false,
                size: 4_200_000,
                modifiedAt: now,
                path: "/사진/여행 사진.jpg"
            ),
            VaultBrowserItem(
                id: "mock-video",
                name: "기록 영상.mp4",
                isDirectory: false,
                size: 128_000_000,
                modifiedAt: now,
                path: "/사진/기록 영상.mp4"
            ),
            VaultBrowserItem(
                id: "mock-report",
                name: "보고서.pdf",
                isDirectory: false,
                size: 860_000,
                modifiedAt: now,
                path: "/문서/보고서.pdf"
            ),
            VaultBrowserItem(
                id: "mock-memo",
                name: "메모.txt",
                isDirectory: false,
                size: 2_400,
                modifiedAt: now,
                path: "/메모.txt"
            ),
            VaultBrowserItem(
                id: "mock-archive",
                name: "백업.zip",
                isDirectory: false,
                size: 52_000_000,
                modifiedAt: now,
                path: "/백업.zip"
            ),
        ]
    }
}

extension BrowserSelection {
    /// 히스토리 복원용으로 선택 집합을 교체합니다.
    mutating func selectedIDsForRestore(_ ids: Set<String>) {
        clear()
        selectAll(Array(ids))
    }
}

extension BrowserDisplayPreferences {
    /// 기기 로컬(UserDefaults)에 저장합니다(이슈 #27).
    /// `enabled`가 `false`이면(테스트·미리보기) 아무것도 하지 않습니다.
    func saveToStorage(if enabled: Bool, key: String = storageKey) {
        if enabled, let data = encodedForStorage() {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// 기기 로컬에 저장된 설정을 복원합니다. 없으면 기본값입니다.
    /// `enabled`가 `false`이면 기본값입니다.
    static func restoredFromStorage(if enabled: Bool, key: String = storageKey) -> BrowserDisplayPreferences {
        guard enabled else {
            return BrowserDisplayPreferences()
        }
        return decoded(fromStorage: UserDefaults.standard.data(forKey: key))
    }
}

extension FavoritesEngine {
    private static let storageKey = "browser.favorites"
    private static let backupKey = "browser.favorites.backup"
    private static let damagedKey = "browser.favorites.damaged"

    /// 기기 로컬(UserDefaults)에 저장합니다. `enabled`가 `false`이면
    /// (테스트·미리보기) 아무것도 하지 않습니다.
    func saveToStorage(if enabled: Bool) {
        if enabled, let data = try? JSONEncoder().encode(document) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    /// 기기 로컬에 저장된 즐겨찾기를 복원합니다. 깨져 있으면 지난번에 잘 읽힌 사본을 씁니다.
    static func restoredFromStorage(if enabled: Bool) -> HealedState<FavoritesEngine> {
        guard enabled else {
            return HealedState()
        }
        let defaults = UserDefaults.standard
        let stored = loadHealing(
            FavoritesDocument.self,
            current: defaults.data(forKey: storageKey),
            backup: defaults.data(forKey: backupKey),
            saveBackup: { defaults.set($0, forKey: backupKey) },
            keepDamaged: { defaults.set($0, forKey: damagedKey) }
        )
        let engine = FavoritesEngine(document: stored.value ?? FavoritesDocument())
        if stored.wasDamaged {
            engine.saveToStorage(if: true)
        }
        return HealedState(value: engine, wasDamaged: stored.wasDamaged)
    }

    /// 로그아웃하면 이전 계정의 사본도 남기지 않습니다.
    static func forgetStoredCopies(if enabled: Bool) {
        if enabled {
            UserDefaults.standard.removeObject(forKey: backupKey)
            UserDefaults.standard.removeObject(forKey: damagedKey)
        }
    }
}

extension BrowserViewModel {
    static let searchPreferencesKey = "browser.searchPreferences"
}
