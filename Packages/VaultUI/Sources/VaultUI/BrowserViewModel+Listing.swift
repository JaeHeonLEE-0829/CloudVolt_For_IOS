import Foundation
import VaultCore

/// 현재 폴더 목록 계산입니다. 결과를 `listingCache`에 두고 다시 씁니다.
public extension BrowserViewModel {
    var folderTree: [VaultBrowserItem] {
        allItems
            .filter(\.isDirectory)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    var selectionSummary: BrowserSelectionSummary {
        let selected = selectedItems
        let selectedPaths = selected.filter(\.isDirectory).map(\.path)
        let descendants = allItems.filter { item in
            !selection.isSelected(item.id)
                && selectedPaths.contains { item.path.hasPrefix($0 + "/") }
        }
        return BrowserSelectionSummary.summarize(
            selected: selected,
            descendants: descendants,
            indexAsOf: indexAsOf
        )
    }

    /// 현재 폴더의 직속 항목입니다. 삭제 유예 중인 항목은 숨깁니다.
    var currentItems: [VaultBrowserItem] {
        let pendingIDs = pendingDeletions.pendingItemIDs
        return children(of: currentPath).filter { !pendingIDs.contains($0.id) }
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

    /// 폴더 하위의 파일 수입니다. 목록이 바뀔 때까지 기억합니다.
    internal func fileCount(inFolder path: String) async -> Int? {
        if let cached = listingCache.fileCounts[path] {
            return cached
        }
        let count = await actions.fileCount(path)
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
        let children = children(of: VaultPath.normalized(folder.path))
        if let cached = listingCache.folderPreviews[folder.path] {
            return cached
        }
        let previews = FolderPreviewSelector.select(from: children, folderPath: folder.path)
        listingCache.folderPreviews[folder.path] = previews
        return previews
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
    var folderPreviews: [String: [VaultBrowserItem]] = [:]
    var fileCounts: [String: Int] = [:]
    var groups: (key: GroupsKey, groups: [BrowserItemGroup])?
}
