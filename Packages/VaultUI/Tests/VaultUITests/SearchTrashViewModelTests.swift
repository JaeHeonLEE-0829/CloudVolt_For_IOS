import Foundation
import VaultCore
import VaultUI
import XCTest

@MainActor
final class SearchViewModelTests: XCTestCase {
    func testSearchScopeAndJump() async throws {
        let viewModel = SearchViewModel(currentFolderPath: "/사진")
        await viewModel.load()
        XCTAssertEqual(viewModel.indexStatus, .ready)
        XCTAssertEqual(viewModel.scopeOptions.count, 2)

        viewModel.query = "여행"
        await viewModel.search()
        XCTAssertEqual(Set(viewModel.results.map(\.item.name)), ["여행 사진.jpg"])
        XCTAssertEqual(viewModel.recentQueries, ["여행"])

        await viewModel.selectScope(.folder(path: "/사진"))
        XCTAssertEqual(viewModel.results.count, 1)
        await viewModel.selectScope(.entireVault)
        XCTAssertFalse(viewModel.results.isEmpty)

        let result = try XCTUnwrap(viewModel.results.first)
        viewModel.jump(to: result)
        let target = try XCTUnwrap(viewModel.consumeJump())
        XCTAssertEqual(target.folderPath, "/사진")
        XCTAssertNil(viewModel.consumeJump())
    }

    /// 색인을 만들지 못하고 끝나면 "만드는 중"에 머물지 않고 다시 시도할 수 있어야 합니다.
    func testUnfinishedIndexSyncShowsFailure() async {
        let actions = SearchActions(
            search: { _, _ in [] },
            indexStatus: { NameIndexStatus.none },
            rebuildIndex: {}
        )
        let viewModel = SearchViewModel(actions: actions)
        await viewModel.load()
        XCTAssertEqual(viewModel.indexStatus, .failed)
    }

    /// 다른 폴더에서 검색을 열면 칩에 없는 옛 폴더 범위를 쓰지 않습니다.
    func testScopeResetsWhenCurrentFolderChanges() async {
        let viewModel = SearchViewModel(currentFolderPath: "/사진")
        await viewModel.selectScope(.folder(path: "/사진"))
        viewModel.currentFolderPath = "/문서"
        XCTAssertEqual(viewModel.scope, .entireVault)
    }

    func testRecentQueryManagement() async {
        let viewModel = SearchViewModel()
        viewModel.query = "메모"
        await viewModel.search()
        XCTAssertEqual(viewModel.recentQueries, ["메모"])
        await viewModel.deleteRecentQuery("메모")
        XCTAssertTrue(viewModel.recentQueries.isEmpty)

        viewModel.query = "문서"
        await viewModel.search()
        await viewModel.clearRecentQueries()
        XCTAssertTrue(viewModel.recentQueries.isEmpty)

        await viewModel.setRecentSearchEnabled(false)
        XCTAssertFalse(viewModel.recentSearchEnabled)
        viewModel.query = "사진"
        await viewModel.search()
        XCTAssertTrue(viewModel.recentQueries.isEmpty)
    }

    func testTypingSearchesWithoutRecordingUntilResultIsOpened() async {
        let viewModel = SearchViewModel()
        viewModel.query = "여행"
        await viewModel.searchAsTyped()
        XCTAssertFalse(viewModel.results.isEmpty)
        XCTAssertFalse(viewModel.isSearching)
        XCTAssertTrue(viewModel.recentQueries.isEmpty)

        await viewModel.recordQuery()
        XCTAssertEqual(viewModel.recentQueries, ["여행"])
    }

    func testBrowserJumpSelectsItem() throws {
        let browser = BrowserViewModel()
        let target = try SearchJumpTarget(
            itemID: XCTUnwrap(browser.allItems.first { $0.name == "여행 사진.jpg" }).id,
            folderPath: "/사진",
            itemName: "여행 사진.jpg"
        )
        browser.jump(to: target)
        XCTAssertEqual(browser.currentPath, "/사진")
        XCTAssertEqual(browser.selectedItems.map(\.name), ["여행 사진.jpg"])
    }
}

@MainActor
final class TrashViewModelTests: XCTestCase {
    func testLoadSelectRestoreAndMarkers() async throws {
        let viewModel = TrashViewModel()
        await viewModel.load()
        XCTAssertEqual(viewModel.items.count, 3)
        XCTAssertEqual(viewModel.undecryptableCount, 1)

        let photo = try XCTUnwrap(viewModel.items.first { $0.decryptedName == "여행 사진.jpg" })
        XCTAssertEqual(viewModel.marker(for: photo)?.kind, .deleted)
        viewModel.toggleSelection(photo)
        XCTAssertTrue(viewModel.hasSelection)
        await viewModel.restoreSelected()
        XCTAssertEqual(viewModel.items.count, 2)
        XCTAssertNotNil(viewModel.noticeMessage)
        XCTAssertFalse(viewModel.hasSelection)
    }

    /// 실패 이유는 이어서 목록을 다시 불러와도 남아 있어야 합니다.
    func testFailureMessageSurvivesReload() async throws {
        var actions = TrashActions.mock
        actions.restore = { items, _ in
            TrashOperationResult(failures: items.map { .init(itemID: $0.id, message: "복원하지 못했어요.") })
        }
        let viewModel = TrashViewModel(actions: actions)
        await viewModel.load()
        try viewModel.toggleSelection(XCTUnwrap(viewModel.items.first))
        await viewModel.restoreSelected()
        XCTAssertEqual(viewModel.errorMessage, "복원하지 못했어요.")
        XCTAssertFalse(viewModel.isWorking)
    }

    func testDeleteAndEmptyConfirmationFlow() async throws {
        let viewModel = TrashViewModel()
        await viewModel.load()
        let memo = try XCTUnwrap(viewModel.items.first { $0.decryptedName == "메모.txt" })
        viewModel.toggleSelection(memo)
        viewModel.requestDeleteSelected()
        XCTAssertTrue(viewModel.showsDeleteConfirmation)
        await viewModel.confirmDeleteSelected()
        XCTAssertFalse(viewModel.showsDeleteConfirmation)
        XCTAssertEqual(viewModel.items.count, 2)

        viewModel.requestEmptyTrash()
        XCTAssertTrue(viewModel.showsEmptyConfirmation)
        await viewModel.confirmEmptyTrash()
        XCTAssertFalse(viewModel.showsEmptyConfirmation)
        XCTAssertTrue(viewModel.items.isEmpty)
    }
}
