import Foundation
import VaultCore

/// 즐겨찾기 화면의 한 칸입니다. 즐겨찾기 폴더이거나 등록한 보관함 항목입니다.
public struct FavoriteEntry: Equatable, Identifiable, Sendable {
    /// 정렬과 표시에 쓰는 값입니다. 즐겨찾기 폴더는 폴더 모양의 항목으로 나타냅니다.
    public var item: VaultBrowserItem
    /// 즐겨찾기 폴더의 ID입니다. 보관함 항목이면 `nil`입니다.
    public var folderID: String?
    /// 보관함에서 찾을 수 없는 항목입니다.
    public var isMissing = false
    /// 크기 같은 지금 정보를 아는지 여부입니다. 모르면 바로 열지 않고 원래 폴더로 갑니다.
    public var isResolved = true

    public var id: String {
        item.id
    }
}

/// 즐겨찾기 등록과 관리입니다. 보관함의 파일은 바꾸지 않습니다.
@MainActor
public extension BrowserViewModel {
    func isFavorite(_ item: VaultBrowserItem) -> Bool {
        favorites.isFavorite(itemID: item.id)
    }

    func toggleFavorite(_ item: VaultBrowserItem) {
        if isFavorite(item) {
            favorites.removeItems(itemIDs: [item.id])
        } else {
            addFavorites([item], toFolder: nil)
        }
    }

    /// 메뉴 대상을 모두 누른 항목과 같은 쪽으로 바꿉니다. 이미 그 상태인 항목은 그대로 둡니다.
    func toggleFavorites(for item: VaultBrowserItem) {
        let wasFavorite = isFavorite(item)
        let targets = menuTargets(for: item).filter { isFavorite($0) == wasFavorite }
        if wasFavorite {
            favorites.removeItems(itemIDs: Set(targets.map(\.id)))
        } else {
            addFavorites(targets, toFolder: nil)
        }
    }

    /// 항목을 즐겨찾기 폴더에 넣습니다. 이미 등록한 항목은 그 폴더로 옮깁니다.
    func addFavorites(_ items: [VaultBrowserItem], toFolder folderID: String?) {
        changeFavorites { favorites in
            for item in items {
                if let existing = favorites.items.first(where: { $0.itemID == item.id }) {
                    try favorites.moveItem(id: existing.id, toFolder: folderID)
                } else {
                    try favorites.addItem(
                        itemID: item.id,
                        itemPath: item.path,
                        isDirectory: item.isDirectory,
                        folderID: folderID,
                        addedAt: clock.now()
                    )
                }
                favoriteItems[item.id] = item
            }
        }
    }

    func createFavoriteFolder(named name: String, parentID: String? = nil) {
        changeFavorites { try $0.createFolder(name: name, parentID: parentID) }
    }

    func renameFavoriteFolder(id: String, to name: String) {
        changeFavorites { try $0.renameFolder(id: id, to: name) }
    }

    /// 고른 칸들을 다른 즐겨찾기 폴더로 옮깁니다. 하나라도 옮길 수 없으면 아무것도 옮기지 않습니다.
    func moveFavorites(_ entries: [FavoriteEntry], toFolder destinationID: String?) {
        changeFavorites { favorites in
            for entry in entries {
                if let folderID = entry.folderID {
                    try favorites.moveFolder(id: folderID, toParent: destinationID)
                } else if let reference = favorites.items.first(where: { $0.itemID == entry.id }) {
                    try favorites.moveItem(id: reference.id, toFolder: destinationID)
                }
            }
        }
    }

    /// 고른 칸들을 즐겨찾기에서 뺍니다. 폴더는 안에 든 등록까지 함께 빠집니다.
    func removeFavorites(_ entries: [FavoriteEntry]) {
        changeFavorites { favorites in
            for folderID in entries.compactMap(\.folderID) where favorites.folder(id: folderID) != nil {
                try favorites.deleteFolder(id: folderID)
            }
            favorites.removeItems(itemIDs: Set(entries.filter { $0.folderID == nil }.map(\.id)))
        }
    }

    func dismissFavoritesError() {
        favoritesErrorMessage = nil
    }

    /// 즐겨찾기 폴더 한 곳의 칸들입니다. 맨 위는 `nil`입니다.
    func favoriteEntries(in folderID: String?) -> [FavoriteEntry] {
        let folders = favorites.childFolders(of: folderID).map { folder in
            FavoriteEntry(
                item: VaultBrowserItem(
                    id: "favorite-folder:\(folder.id)",
                    name: folder.name,
                    isDirectory: true,
                    path: folder.name
                ),
                folderID: folder.id
            )
        }
        let visible = favorites.childItems(of: folderID).filter {
            hiddenItems[$0.itemID] == nil && !isInHiddenFolder($0.itemPath)
        }
        let items = visible.map { reference in
            let item = favoriteItems[reference.itemID]
            return FavoriteEntry(
                item: item ?? VaultBrowserItem(
                    id: reference.itemID,
                    name: VaultPath.lastComponent(of: reference.itemPath),
                    isDirectory: reference.isDirectory,
                    path: reference.itemPath
                ),
                isMissing: missingFavoriteIDs.contains(reference.itemID),
                isResolved: item != nil
            )
        }
        return folders + items
    }

    /// 즐겨찾기 폴더 타일에 보여 줄 사진·동영상입니다.
    func favoriteFolderPreviews(folderID: String) -> [VaultBrowserItem] {
        guard favoritePreferences.folderPreviewsEnabled else {
            return []
        }
        let media = favorites.childItems(of: folderID)
            .compactMap { favoriteItems[$0.itemID] }
            .filter { ($0.kind == .image || $0.kind == .video) && !isHidden($0) }
        return Array(media.prefix(4))
    }

    /// 등록한 항목의 이름·위치·크기를 지금 보관함에 맞춥니다.
    func refreshFavoriteItems() async {
        let ids = Set(favorites.items.map(\.itemID))
        let indexed = await actions.itemsByID(Array(ids))
        var found = Dictionary((indexed ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // 방금 바꾼 이름이나 위치는 색인보다 화면 목록이 먼저 압니다.
        for item in allItems where ids.contains(item.id) {
            found[item.id] = item
        }
        favoriteItems = found
        missingFavoriteIDs = indexed == nil ? [] : ids.subtracting(found.keys)
        var updated = favorites
        if updated.refreshPaths(from: found) {
            favorites = updated
        }
    }

    /// 실패하면 즐겨찾기를 그대로 두고 이유를 알립니다.
    private func changeFavorites(_ change: (inout FavoritesEngine) throws -> Void) {
        var updated = favorites
        do {
            try change(&updated)
            favorites = updated
            favoritesErrorMessage = nil
        } catch {
            favoritesErrorMessage = (error as? LocalizedError)?.errorDescription
                ?? "즐겨찾기를 바꾸지 못했어요. 잠시 후 다시 시도해 주세요."
        }
    }
}

/// 보관함 뒤로 가기 단추와 뒤로 쓸기가 할 일입니다.
public enum BrowserBackAction: Equatable, Sendable {
    /// 히스토리의 이전 위치로 돌아갑니다.
    case back
    /// 즐겨찾기에서 연 폴더의 맨 위라서 즐겨찾기 화면으로 돌아갑니다.
    case favorites
    /// 돌아갈 히스토리가 없어 상위 폴더로 올라갑니다.
    case up
}

/// 즐겨찾기에서 연 폴더의 탐색과 뒤로 가기입니다.
@MainActor
public extension BrowserViewModel {
    /// 지금 위치가 즐겨찾기에서 연 폴더의 맨 위인지 여부입니다.
    var returnsToFavoritesOnBack: Bool {
        history.isAtFavoritesEntry
    }

    /// 지금 뒤로 가기가 할 일입니다. 즐겨찾기에서 연 폴더의 맨 위에서는 보관함의
    /// 이전 위치가 아니라 즐겨찾기 화면으로 돌아갑니다.
    var backAction: BrowserBackAction {
        if returnsToFavoritesOnBack {
            return .favorites
        }
        return history.canGoBack ? .back : .up
    }

    /// 뒤로 가기 단추에 보여 줄 돌아갈 곳의 이름입니다.
    var backDestinationTitle: String {
        switch backAction {
        case .favorites:
            "즐겨찾기"
        case .back:
            VaultPath.lastComponent(of: history.entries[history.currentIndex - 1].path)
        case .up:
            VaultPath.lastComponent(of: VaultPath.parent(of: currentPath))
        }
    }

    /// 즐겨찾기에서 폴더를 엽니다. 그 폴더가 이 탐색의 맨 위가 되어, 하위 폴더에서는
    /// 뒤로 갈 때마다 한 단계씩 위로 올라가고 맨 위에서는 즐겨찾기 화면으로 돌아갑니다.
    func openFromFavorites(path: String) {
        endSelection()
        navigate(to: path)
        history.markFavoritesEntry()
    }

    /// 즐겨찾기에서 항목의 원래 위치로 가서 그 항목을 골라 둡니다.
    func jumpFromFavorites(to target: SearchJumpTarget) {
        openFromFavorites(path: target.folderPath)
        select(target, isSelectionMode: false)
    }

    /// 즐겨찾기에서 연 탐색을 끝냅니다. 보관함 탭을 떠날 때 부릅니다.
    func endFavoritesEntry() {
        history.clearFavoritesEntry()
    }
}
