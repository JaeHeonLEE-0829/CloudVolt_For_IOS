import Foundation
import VaultCore

/// 현재 폴더 목록 계산입니다. 결과를 `listingCache`에 두고 다시 씁니다.
public extension BrowserViewModel {
    var breadcrumbs: [BreadcrumbSegment] {
        BreadcrumbSegment.trail(for: currentPath)
    }

    var selectedItems: [VaultBrowserItem] {
        allItems.filter { selection.isSelected($0.id) }
    }

    /// 색인 재구축/증분 갱신 뒤 기준 시각을 반영합니다.
    func updateIndexAsOf(_ date: Date?) {
        indexAsOf = date
    }

    var folderTree: [VaultBrowserItem] {
        allItems
            .filter { $0.isDirectory && !isHidden($0) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// 아이패드 사이드바의 폴더 나무입니다. 펼친 폴더만 그 아래 폴더를 바로 밑에 넣습니다.
    func sidebarFolderRows(expanded: Set<String>) -> [SidebarFolderRow] {
        let pendingIDs = pendingDeletions.pendingItemIDs
        func rows(under path: String, depth: Int) -> [SidebarFolderRow] {
            children(of: path)
                .filter { $0.isDirectory && !pendingIDs.contains($0.id) && hiddenItems[$0.id] == nil }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .flatMap { folder in
                    [SidebarFolderRow(folder: folder, depth: depth)]
                        + (expanded.contains(folder.path) ? rows(under: folder.path, depth: depth + 1) : [])
                }
        }
        return rows(under: VaultPath.root, depth: 0)
    }

    /// 안을 불러왔는데 폴더가 없으면 펼칠 것이 없습니다. 아직 모르면 펼칠 수 있다고 봅니다.
    func sidebarCanExpand(_ folder: VaultBrowserItem) -> Bool {
        let isKnown = actions.loadFolderItems == nil || folderLoadStates[folder.path] == .loaded
        return !isKnown || children(of: folder.path).contains { $0.isDirectory && hiddenItems[$0.id] == nil }
    }

    var selectionSummary: BrowserSelectionSummary {
        selectionSummary(of: selectedItems)
    }

    func selectionSummary(of selected: [VaultBrowserItem]) -> BrowserSelectionSummary {
        let selectedIDs = Set(selected.map(\.id))
        let selectedPaths = selected.filter(\.isDirectory).map(\.path)
        let descendants = allItems.filter { item in
            !selectedIDs.contains(item.id)
                && selectedPaths.contains { item.path.hasPrefix($0 + "/") }
        }
        return BrowserSelectionSummary.summarize(
            selected: selected,
            descendants: descendants,
            indexAsOf: indexAsOf
        )
    }

    /// 현재 폴더의 직속 항목입니다. 삭제 유예 중인 항목과 숨긴 항목은 뺍니다.
    var currentItems: [VaultBrowserItem] {
        let pendingIDs = pendingDeletions.pendingItemIDs
        return children(of: currentPath).filter { !pendingIDs.contains($0.id) && hiddenItems[$0.id] == nil }
    }

    var groups: [BrowserItemGroup] {
        let now = clock.now()
        let key = BrowserListingCache.GroupsKey(
            path: currentPath,
            preferences: preferences,
            pendingIDs: pendingDeletions.pendingItemIDs,
            day: Calendar.current.startOfDay(for: now)
        )
        // 캐시를 쓰더라도 목록이 바뀌면 화면이 다시 그려지도록 먼저 읽습니다.
        let items = currentItems
        if let cached = listingCache.groups, cached.key == key {
            return cached.groups
        }
        let groups = BrowserSorter.grouped(items, preferences: preferences, now: now)
        listingCache.groups = (key, groups)
        return groups
    }

    /// 폴더의 직속 항목입니다. 폴더별 색인은 목록이 바뀔 때만 다시 만듭니다.
    internal func children(of path: String) -> [VaultBrowserItem] {
        let items = allItems
        if listingCache.childrenByPath == nil {
            listingCache.childrenByPath = Dictionary(grouping: items) { VaultPath.parent(of: $0.path) }
        }
        return listingCache.childrenByPath?[path] ?? []
    }

    /// 폴더 하위의 파일 수입니다. 아직 모르면 `nil`입니다. 목록이 바뀔 때까지 기억합니다.
    internal func fileCount(inFolder path: String) async -> Int? {
        if let cached = listingCache.fileCounts[path] {
            return cached
        }
        var count = await actions.fileCount(path)
        for hidden in hiddenItems.values where hidden.path.hasPrefix(path + "/") {
            // 숨긴 폴더 안에서 따로 숨긴 것은 그 폴더의 수에 이미 들어 있습니다.
            if let total = count, !isInHiddenFolder(VaultPath.parent(of: hidden.path)) {
                count = await total - (hidden.isDirectory ? actions.fileCount(hidden.path) ?? 0 : 1)
            }
        }
        // 방금 연 폴더는 색인보다 화면 목록이 먼저 압니다.
        if (count ?? 0) == 0, folderLoadStates[path] == .loaded {
            let children = children(of: path)
            if children.isEmpty {
                count = 0
            } else if children.contains(where: { !$0.isDirectory }) {
                count = nil
            }
        }
        if let count {
            listingCache.fileCounts[path] = count
        }
        return count
    }

    /// 폴더 타일 2×2 미리보기용 첫 4개 미디어 항목입니다.
    func folderPreviewItems(for folder: VaultBrowserItem) -> [VaultBrowserItem] {
        guard preferences.folderPreviewsEnabled, folder.isDirectory else {
            return []
        }
        let children = children(of: VaultPath.normalized(folder.path)).filter { hiddenItems[$0.id] == nil }
        if let cached = listingCache.folderPreviews[folder.path] {
            return cached
        }
        let previews = FolderPreviewSelector.select(from: children, folderPath: folder.path)
        listingCache.folderPreviews[folder.path] = previews
        return previews
    }
}

/// 사이드바 폴더 나무의 한 줄입니다. `depth`는 맨 위 폴더가 0입니다.
public struct SidebarFolderRow: Identifiable, Equatable, Sendable {
    public let folder: VaultBrowserItem
    public let depth: Int

    public var id: String {
        folder.id
    }
}

/// 보관함 목록에서 계산한 값입니다. 목록이 바뀌면 통째로 버립니다.
struct BrowserListingCache {
    struct GroupsKey: Equatable {
        let path: String
        let preferences: BrowserDisplayPreferences
        let pendingIDs: Set<String>
        /// 날짜 분류("오늘" 등)가 자정에 바뀌도록 넣습니다.
        let day: Date
    }

    var childrenByPath: [String: [VaultBrowserItem]]?
    var hiddenFolderPaths: [String]?
    var folderPreviews: [String: [VaultBrowserItem]] = [:]
    var fileCounts: [String: Int] = [:]
    var groups: (key: GroupsKey, groups: [BrowserItemGroup])?
}
