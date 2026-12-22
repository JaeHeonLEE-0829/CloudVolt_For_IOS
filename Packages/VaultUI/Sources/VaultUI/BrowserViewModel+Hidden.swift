import Foundation
import VaultCore

/// 파일과 폴더 숨기기입니다. 이 기기의 화면에서만 가리고, 보관함의 파일은 옮기거나 바꾸지 않습니다.
@MainActor
public extension BrowserViewModel {
    /// 직접 숨겼거나 숨긴 폴더 안에 있는 항목인지 여부입니다.
    func isHidden(_ item: VaultBrowserItem) -> Bool {
        hiddenItems[item.id] != nil || isInHiddenFolder(item.path)
    }

    /// 숨긴 폴더이거나 그 아래의 경로인지 여부입니다.
    internal func isInHiddenFolder(_ path: String) -> Bool {
        guard !hiddenItems.isEmpty else {
            return false
        }
        let folders = listingCache.hiddenFolderPaths ?? hiddenItems.values.filter(\.isDirectory).map(\.path)
        listingCache.hiddenFolderPaths = folders
        return folders.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    func hide(_ items: [VaultBrowserItem]) {
        hiddenItems.merge(items.map { ($0.id, $0) }) { _, new in new }
        endSelection()
        // 뒤로·앞으로 가기로 숨긴 폴더가 다시 열리지 않게 합니다.
        if history.entries.contains(where: { isInHiddenFolder($0.path) }) {
            let path = isInHiddenFolder(currentPath) ? VaultPath.root : currentPath
            history = BrowserNavigationHistory()
            history.navigate(to: path)
        }
    }

    func unhide(ids: Set<String>) {
        hiddenItems = hiddenItems.filter { !ids.contains($0.key) }
    }

    /// 다른 곳에서 바뀐 이름과 위치를 맞춥니다. 색인에 없는 항목은 저절로 드러나지 않게 그대로 둡니다.
    func refreshHiddenItems() async {
        guard !hiddenItems.isEmpty, let found = await actions.itemsByID(Array(hiddenItems.keys)) else {
            return
        }
        var updated = hiddenItems
        for item in found where updated[item.id] != nil {
            updated[item.id] = item
        }
        if updated != hiddenItems {
            hiddenItems = updated
        }
    }

    /// 지우려는 폴더 안에 든 숨긴 항목의 수입니다. 모르고 함께 지우지 않게 알립니다.
    var hiddenCountInDeleteConfirmation: Int {
        let folders = deleteConfirmationItems.filter(\.isDirectory)
        return hiddenItems.values.count { hidden in
            folders.contains { hidden.path.hasPrefix($0.path + "/") }
        }
    }

    private static let hiddenItemsKey = "browser.hiddenItems"

    internal func saveHiddenItems() {
        if persistsPreferences, let data = try? JSONEncoder().encode(Array(hiddenItems.values)) {
            UserDefaults.standard.set(data, forKey: Self.hiddenItemsKey)
        }
    }

    internal static func restoredHiddenItems(if enabled: Bool) -> [String: VaultBrowserItem] {
        guard enabled,
              let data = UserDefaults.standard.data(forKey: hiddenItemsKey),
              let items = try? JSONDecoder().decode([VaultBrowserItem].self, from: data)
        else {
            return [:]
        }
        return Dictionary(items.map { ($0.id, $0) }) { first, _ in first }
    }
}
