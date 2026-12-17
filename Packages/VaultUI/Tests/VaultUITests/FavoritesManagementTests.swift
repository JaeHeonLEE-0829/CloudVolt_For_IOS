import VaultCore
@testable import VaultUI
import XCTest

/// 즐겨찾기 화면이 쓰는 동작입니다.
@MainActor
final class FavoritesManagementTests: XCTestCase {
    private let photo = VaultBrowserItem(id: "p", name: "a.jpg", isDirectory: false, size: 10, path: "/사진/a.jpg")
    private let folder = VaultBrowserItem(id: "f", name: "사진", isDirectory: true, path: "/사진")

    func testEntriesShowFoldersAndItemsOfOnePlace() throws {
        let viewModel = BrowserViewModel(items: [photo, folder])
        viewModel.createFavoriteFolder(named: "여행")
        let tripID = try XCTUnwrap(viewModel.favorites.folders.first?.id)
        viewModel.toggleFavorite(folder)
        viewModel.addFavorites([photo], toFolder: tripID)

        XCTAssertEqual(viewModel.favoriteEntries(in: nil).map(\.item.name), ["여행", "사진"])
        XCTAssertEqual(viewModel.favoriteEntries(in: tripID).map(\.id), ["p"])
        XCTAssertEqual(viewModel.favoriteFolderPreviews(folderID: tripID).map(\.id), ["p"])

        // 이미 등록한 항목은 두 번 들어가지 않고 옮겨집니다.
        viewModel.addFavorites([photo], toFolder: nil)
        XCTAssertTrue(viewModel.favoriteEntries(in: tripID).isEmpty)
        XCTAssertEqual(viewModel.favorites.items.count, 2)
    }

    func testFailedMoveChangesNothing() throws {
        let viewModel = BrowserViewModel(items: [photo])
        viewModel.createFavoriteFolder(named: "여행")
        let tripID = try XCTUnwrap(viewModel.favorites.folders.first?.id)
        viewModel.toggleFavorite(photo)
        let before = viewModel.favorites

        // 사진은 옮길 수 있지만 폴더는 자기 안으로 옮길 수 없습니다.
        viewModel.moveFavorites(viewModel.favoriteEntries(in: nil).reversed(), toFolder: tripID)
        XCTAssertEqual(viewModel.favorites, before)
        XCTAssertNotNil(viewModel.favoritesErrorMessage)
    }

    func testRemovingFolderRemovesItsRegistrations() throws {
        let viewModel = BrowserViewModel(items: [photo])
        viewModel.createFavoriteFolder(named: "여행")
        let tripID = try XCTUnwrap(viewModel.favorites.folders.first?.id)
        viewModel.addFavorites([photo], toFolder: tripID)
        viewModel.removeFavorites(viewModel.favoriteEntries(in: nil))
        XCTAssertTrue(viewModel.favorites.items.isEmpty)
        XCTAssertFalse(viewModel.isFavorite(photo))
    }

    func testRefreshFollowsRenamesAndMarksMissingOnlyWithIndex() async {
        var renamed = photo
        renamed.name = "b.jpg"
        renamed.path = "/사진/b.jpg"
        var actions = BrowserActions.mock
        let withoutIndex = BrowserViewModel(items: [], actions: actions)
        withoutIndex.toggleFavorite(photo)
        await withoutIndex.refreshFavoriteItems()
        XCTAssertFalse(withoutIndex.favoriteEntries(in: nil)[0].isMissing)
        XCTAssertFalse(withoutIndex.favoriteEntries(in: nil)[0].isResolved)

        actions.itemsByID = { [renamed] _ in [renamed] }
        let viewModel = BrowserViewModel(items: [], actions: actions)
        viewModel.toggleFavorite(photo)
        viewModel.toggleFavorite(folder)
        await viewModel.refreshFavoriteItems()
        let entries = viewModel.favoriteEntries(in: nil)
        XCTAssertEqual(entries.first { $0.id == "p" }?.item.name, "b.jpg")
        XCTAssertEqual(entries.first { $0.id == "f" }?.isMissing, true)
        XCTAssertEqual(viewModel.favorites.items.first { $0.itemID == "p" }?.itemPath, "/사진/b.jpg")
    }
}
