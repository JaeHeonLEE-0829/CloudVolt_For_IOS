import Foundation
import Observation
import VaultCore

/// 탐색기 탭입니다. iPhone 4탭과 iPad 사이드바가 공유합니다.
public enum BrowserTab: String, CaseIterable, Equatable, Sendable {
    case vault
    case favorites
    case transfers
    case more

    public var koreanTitle: String {
        switch self {
        case .vault: "보관함"
        case .favorites: "즐겨찾기"
        case .transfers: "전송"
        case .more: "더보기"
        }
    }

    public var systemImage: String {
        switch self {
        case .vault: "lock.shield"
        case .favorites: "star"
        case .transfers: "arrow.up.arrow.down"
        case .more: "ellipsis.circle"
        }
    }
}

/// 실제 Drive 작업 경계입니다. 기본값은 목 데이터만 바꿉니다.
///
/// 실계정 연동은 어댑터가 이 클로저들을 채울 때 완성됩니다. 오류 메시지에
/// 토큰이나 Drive 식별자를 넣지 마세요.
public struct BrowserActions: Sendable {
    public var createFolder: @Sendable (_ name: String, _ parentPath: String) async throws -> VaultBrowserItem
    public var rename: @Sendable (_ item: VaultBrowserItem, _ newName: String) async throws -> VaultBrowserItem
    public var move: @Sendable (_ items: [VaultBrowserItem], _ destinationPath: String, _ policy: MoveConflictPolicy) async throws -> Void
    public var trash: @Sendable (_ items: [VaultBrowserItem]) async throws -> Void

    public init(
        createFolder: @escaping @Sendable (String, String) async throws -> VaultBrowserItem,
        rename: @escaping @Sendable (VaultBrowserItem, String) async throws -> VaultBrowserItem,
        move: @escaping @Sendable ([VaultBrowserItem], String, MoveConflictPolicy) async throws -> Void,
        trash: @escaping @Sendable ([VaultBrowserItem]) async throws -> Void
    ) {
        self.createFolder = createFolder
        self.rename = rename
        self.move = move
        self.trash = trash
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

/// 보관함 탐색기 뷰 모델입니다. 정렬·분류·충돌·Undo 로직은 VaultCore가 맡습니다.
@MainActor
@Observable
public final class BrowserViewModel {
    public internal(set) var allItems: [VaultBrowserItem] = []
    public internal(set) var history = BrowserNavigationHistory()
    public var preferences = BrowserDisplayPreferences()
    public var selection = BrowserSelection()
    public internal(set) var favorites = FavoritesEngine()
    public internal(set) var pendingDeletions = PendingDeletionManager()
    public var deleteUndoDuration: DeleteUndoDuration = .default
    public internal(set) var errorMessage: String?
    /// 호버 미리보기 크기(px)입니다. 200~1000 범위로 제한합니다.
    public var hoverPreviewSize: Double = 400 {
        didSet {
            hoverPreviewSize = min(1_000, max(200, hoverPreviewSize))
        }
    }

    @ObservationIgnored
    let actions: BrowserActions
    @ObservationIgnored
    let clock: any BrowserClock
    @ObservationIgnored
    var expiryTask: Task<Void, Never>?

    public nonisolated init(
        items: [VaultBrowserItem] = BrowserViewModel.mockItems,
        preferences: BrowserDisplayPreferences = BrowserDisplayPreferences(),
        favorites: FavoritesEngine = FavoritesEngine(),
        deleteUndoDuration: DeleteUndoDuration = .default,
        actions: BrowserActions = .mock,
        clock: any BrowserClock = SystemBrowserClock()
    ) {
        allItems = items
        history = BrowserNavigationHistory()
        self.preferences = preferences
        selection = BrowserSelection()
        self.favorites = favorites
        pendingDeletions = PendingDeletionManager()
        self.deleteUndoDuration = deleteUndoDuration
        errorMessage = nil
        hoverPreviewSize = 400
        self.actions = actions
        self.clock = clock
    }

    // MARK: - 현재 폴더

    public var currentPath: String {
        history.currentPath
    }

    public var breadcrumbs: [BreadcrumbSegment] {
        BreadcrumbSegment.trail(for: currentPath)
    }

    /// 현재 폴더의 직속 항목입니다. 삭제 유예 중인 항목은 숨깁니다.
    public var currentItems: [VaultBrowserItem] {
        let pendingIDs = pendingDeletions.pendingItemIDs
        return allItems.filter {
            VaultPath.parent(of: $0.path) == currentPath && !pendingIDs.contains($0.id)
        }
    }

    public var groups: [BrowserItemGroup] {
        BrowserSorter.grouped(currentItems, preferences: preferences, now: clock.now())
    }

    public var folderTree: [VaultBrowserItem] {
        allItems
            .filter(\.isDirectory)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public var selectedItems: [VaultBrowserItem] {
        allItems.filter { selection.isSelected($0.id) }
    }

    public var selectionSummary: BrowserSelectionSummary {
        let selected = selectedItems
        let selectedPaths = selected.filter(\.isDirectory).map(\.path)
        let descendants = allItems.filter { item in
            !selection.isSelected(item.id)
                && selectedPaths.contains { item.path.hasPrefix($0 + "/") }
        }
        return BrowserSelectionSummary.summarize(selected: selected, descendants: descendants)
    }

    /// 폴더 타일 2×2 미리보기용 첫 4개 미디어 항목입니다.
    public func folderPreviewItems(for folder: VaultBrowserItem) -> [VaultBrowserItem] {
        guard preferences.folderPreviewsEnabled, folder.isDirectory else {
            return []
        }
        return FolderPreviewSelector.select(from: allItems, folderPath: folder.path)
    }

    // MARK: - 이동

    public func open(_ item: VaultBrowserItem) {
        guard item.isDirectory else {
            selection = BrowserSelection(selectedIDs: [item.id], isSelectionMode: selection.isSelectionMode)
            return
        }
        saveCurrentViewState()
        history.navigate(to: item.path)
        restoreViewState()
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

    private func saveCurrentViewState() {
        history.updateCurrent(
            scrollAnchorItemID: selection.selectedIDs.sorted().first,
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

    public func selectAllCurrent() {
        selection.isSelectionMode = true
        selection.selectAll(currentItems.map(\.id))
    }

    public func endSelection() {
        selection.endSelectionMode()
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
