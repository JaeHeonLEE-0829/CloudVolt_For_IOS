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

    /// 읽는 동안에도 고르고 지울 수 있고, 지운 항목은 늦게 온 목록에 다시 나타나지 않습니다.
    func testPartialListingCanBeUsedWhileLoading() async {
        let gate = TrashLoadGate(items: (0 ..< 1_200).map(makeItem))
        var actions = TrashActions.mock
        actions.load = { try await gate.load($0) }
        actions.deletePermanently = { TrashOperationResult(succeededIDs: $0.map(\.id)) }
        let viewModel = TrashViewModel(actions: actions)
        let loading = Task { await viewModel.load() }
        await gate.waitUntilPartialIsShown()
        XCTAssertTrue(viewModel.isLoading)
        XCTAssertEqual(viewModel.items.count, 600)
        XCTAssertEqual(viewModel.readCount, 600)
        XCTAssertEqual(viewModel.visibleItems.count, 500)
        XCTAssertTrue(viewModel.hasMoreRows)

        viewModel.toggleSelection(makeItem(0))
        viewModel.toggleSelection(makeItem(1))
        await viewModel.confirmDeleteSelected()
        viewModel.toggleSelection(makeItem(2))
        XCTAssertEqual(viewModel.items.count, 598)

        await gate.finish()
        await loading.value
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertEqual(viewModel.items.count, 1_198)
        XCTAssertFalse(viewModel.items.contains { $0.id == "item-0" })
        XCTAssertEqual(viewModel.selectedIDs, ["item-2"])
    }

    /// 화면을 떠나면 멈추고, 다시 들어오면 지난 목록을 그대로 보여 주며 새로 읽습니다.
    func testLeavingCancelsAndComingBackKeepsList() async {
        let gate = TrashLoadGate(items: (0 ..< 1_200).map(makeItem))
        var actions = TrashActions.mock
        actions.load = { try await gate.load($0) }
        let viewModel = TrashViewModel(actions: actions)
        let first = Task { await viewModel.load() }
        await gate.waitUntilPartialIsShown()
        viewModel.leave()
        await first.value
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertFalse(viewModel.isIncomplete)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.items.count, 600)

        let second = Task { await viewModel.load() }
        await gate.waitUntilPartialIsShown()
        XCTAssertTrue(viewModel.isLoading)
        XCTAssertEqual(viewModel.items.count, 600)
        viewModel.reset()
        await second.value
        XCTAssertTrue(viewModel.items.isEmpty)
        XCTAssertFalse(viewModel.isLoading)
    }

    func testIncompleteListingKeepsItemsAndOffersRetry() async {
        var actions = TrashActions.mock
        let items = (0 ..< 3).map(makeItem)
        actions.load = { _ in VaultTrashListing(items: items, undecryptableCount: 0, isComplete: false) }
        let viewModel = TrashViewModel(actions: actions)
        await viewModel.load()
        XCTAssertTrue(viewModel.isIncomplete)
        XCTAssertEqual(viewModel.items.count, 3)
    }

    private nonisolated func makeItem(_ index: Int) -> VaultTrashItem {
        VaultTrashItem(
            id: "item-\(index)",
            decryptedName: "\(index).txt",
            originalPath: nil,
            isDirectory: false,
            encryptedName: "dummy"
        )
    }
}

/// 절반을 먼저 주고, 끝내라고 할 때까지 기다리는 가짜 읽기입니다.
private actor TrashLoadGate {
    private let items: [VaultTrashItem]
    private var isPartialShown = false
    private var isFinished = false

    init(items: [VaultTrashItem]) {
        self.items = items
    }

    func load(_ onPartial: @Sendable (VaultTrashListing) async -> Void) async throws -> VaultTrashListing {
        let half = Array(items.prefix(items.count / 2))
        await onPartial(
            VaultTrashListing(items: half, undecryptableCount: 0, readCount: half.count, isComplete: false)
        )
        isPartialShown = true
        while !isFinished {
            try await Task.sleep(for: .milliseconds(5))
        }
        return VaultTrashListing(items: items, undecryptableCount: 0, readCount: items.count)
    }

    func waitUntilPartialIsShown() async {
        while !isPartialShown {
            try? await Task.sleep(for: .milliseconds(5))
        }
        isPartialShown = false
    }

    func finish() {
        isFinished = true
    }
}
