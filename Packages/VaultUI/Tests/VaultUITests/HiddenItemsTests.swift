import VaultCore
@testable import VaultUI
import XCTest

/// 파일과 폴더 숨기기입니다.
@MainActor
final class HiddenItemsTests: XCTestCase {
    private let folder = VaultBrowserItem(id: "f", name: "비밀", isDirectory: true, path: "/a/비밀")
    private let inside = VaultBrowserItem(id: "i", name: "1.jpg", isDirectory: false, size: 1, path: "/a/비밀/1.jpg")
    private let sibling = VaultBrowserItem(id: "s", name: "비밀번호.txt", isDirectory: false, path: "/a/비밀번호.txt")
    private let photo = VaultBrowserItem(id: "p", name: "2.jpg", isDirectory: false, size: 1, path: "/a/2.jpg")
    private let parent = VaultBrowserItem(id: "a", name: "a", isDirectory: true, path: "/a")

    private func makeViewModel(actions: BrowserActions = .mock) -> BrowserViewModel {
        let viewModel = BrowserViewModel(items: [parent, folder, inside, sibling, photo], actions: actions)
        viewModel.navigate(to: "/a")
        return viewModel
    }

    func testHidingRemovesItemsEverywhereAndUnhidingBringsThemBack() {
        let viewModel = makeViewModel()
        viewModel.addFavorites([inside, photo, sibling], toFolder: nil)
        // 목록을 한 번 계산해 둔 뒤에도 바로 빠져야 합니다.
        XCTAssertEqual(viewModel.groups.flatMap(\.items).count, 3)
        viewModel.selection.isSelectionMode = true
        viewModel.hide([folder, photo])

        XCTAssertEqual(viewModel.groups.flatMap(\.items).map(\.id), ["s"])
        XCTAssertEqual(viewModel.sidebarFolderRows(expanded: ["/a"]).map(\.id), ["a"])
        XCTAssertFalse(viewModel.sidebarCanExpand(parent))
        XCTAssertEqual(viewModel.folderTree, [parent])
        XCTAssertEqual(viewModel.favoriteEntries(in: nil).map(\.id), ["s"])
        XCTAssertEqual(viewModel.folderPreviewItems(for: parent), [])
        XCTAssertTrue(viewModel.isHidden(inside))
        XCTAssertFalse(viewModel.isHidden(sibling))
        XCTAssertFalse(viewModel.selection.isSelectionMode)
        XCTAssertEqual(viewModel.children(of: folder.path), [inside])

        viewModel.unhide(ids: ["f", "p"])
        XCTAssertEqual(viewModel.currentItems.count, 3)
        XCTAssertFalse(viewModel.isHidden(inside))
    }

    func testBackCannotReopenHiddenFolder() {
        let viewModel = makeViewModel()
        viewModel.open(folder)
        viewModel.goBack()
        viewModel.hide([folder])
        XCTAssertEqual(viewModel.currentPath, "/a")
        XCTAssertFalse(viewModel.history.canGoForward)
        viewModel.goBack()
        XCTAssertEqual(viewModel.currentPath, VaultPath.root)
    }

    func testHiddenNameStillConflictsAndDeletingParentWarns() async {
        let viewModel = makeViewModel()
        viewModel.hide([folder])
        await viewModel.createFolder(named: "비밀")
        XCTAssertNotNil(viewModel.errorMessage)
        viewModel.askToDelete(items: [parent])
        XCTAssertEqual(viewModel.hiddenCountInDeleteConfirmation, 1)
    }

    func testRefreshFollowsRenameAndKeepsUnknownItems() async {
        var renamed = folder
        renamed.path = "/b/비밀"
        var actions = BrowserActions.mock
        actions.itemsByID = { [renamed] _ in [renamed] }
        let viewModel = makeViewModel(actions: actions)
        viewModel.hide([folder, photo])
        await viewModel.refreshHiddenItems()
        XCTAssertTrue(viewModel.isInHiddenFolder("/b/비밀/1.jpg"))
        XCTAssertNotNil(viewModel.hiddenItems["p"])
    }

    func testBackupKeepsHiddenItemsAndReadsOldBackups() async throws {
        let viewModel = makeViewModel()
        viewModel.hide([photo])
        let data = try JSONEncoder().encode(viewModel.stateBackup)
        viewModel.unhide(ids: ["p"])
        viewModel.hide([folder])
        try await viewModel.restore(JSONDecoder().decode(BrowserStateBackup.self, from: data))
        XCTAssertEqual(Set(viewModel.hiddenItems.keys), ["p", "f"])

        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["hiddenItems"] = nil
        let oldData = try JSONSerialization.data(withJSONObject: old)
        XCTAssertNil(try JSONDecoder().decode(BrowserStateBackup.self, from: oldData).hiddenItems)

        viewModel.clearItems()
        XCTAssertTrue(viewModel.hiddenItems.isEmpty)
    }
}
