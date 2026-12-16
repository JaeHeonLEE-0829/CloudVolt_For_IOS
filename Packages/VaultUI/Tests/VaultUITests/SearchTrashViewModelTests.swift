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
