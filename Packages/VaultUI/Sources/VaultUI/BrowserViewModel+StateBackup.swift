import Foundation
import VaultCore

/// 안전 스냅샷에 넣는 즐겨찾기와 보기 설정입니다. 비밀번호나 토큰은 넣지 않습니다.
public struct BrowserStateBackup: Codable, Equatable, Sendable {
    public static let fileName = "browser.json"

    var favorites: FavoritesDocument
    var preferences: BrowserDisplayPreferences
    var favoritePreferences: BrowserDisplayPreferences
    var searchPreferences: BrowserDisplayPreferences
    var deleteUndoDuration: DeleteUndoDuration
    /// 1.0.25까지의 백업에는 없습니다.
    var hiddenItems: [VaultBrowserItem]?
}

@MainActor
public extension BrowserViewModel {
    var stateBackup: BrowserStateBackup {
        BrowserStateBackup(
            favorites: favorites.document,
            preferences: preferences,
            favoritePreferences: favoritePreferences,
            searchPreferences: searchPreferences,
            deleteUndoDuration: deleteUndoDuration,
            hiddenItems: Array(hiddenItems.values)
        )
    }

    /// 즐겨찾기와 보기 설정을 백업 때로 되돌립니다. 보관함의 파일은 바꾸지 않습니다.
    func restore(_ backup: BrowserStateBackup) async {
        favorites = FavoritesEngine(document: backup.favorites)
        preferences = backup.preferences
        favoritePreferences = backup.favoritePreferences
        searchPreferences = backup.searchPreferences
        deleteUndoDuration = backup.deleteUndoDuration
        // 백업 뒤에 숨긴 항목이 드러나지 않게 지금 숨긴 것에 더합니다.
        hide(backup.hiddenItems ?? [])
        await refreshFavoriteItems()
    }
}
