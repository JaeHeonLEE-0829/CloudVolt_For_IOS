import VaultCore
@testable import VaultUI
import XCTest

/// 계산해 둔 폴더 목록이 원본이 바뀌면 따라 바뀌는지 확인합니다(이슈 #12).
@MainActor
final class BrowserListingCacheTests: XCTestCase {
    func testListingFollowsChanges() throws {
        let viewModel = BrowserViewModel()
        let before = viewModel.groups.flatMap(\.items)
        XCTAssertEqual(viewModel.groups.flatMap(\.items), before)

        let removed = try XCTUnwrap(before.first)
        viewModel.allItems.removeAll { $0.id == removed.id }
        XCTAssertEqual(viewModel.currentItems.count, before.count - 1)
        XCTAssertFalse(viewModel.groups.flatMap(\.items).contains { $0.id == removed.id })

        viewModel.preferences.sortDirection = .descending
        let descending = viewModel.groups.flatMap(\.items).map(\.id)
        viewModel.preferences.sortDirection = .ascending
        XCTAssertNotEqual(viewModel.groups.flatMap(\.items).map(\.id), descending)
    }

    /// 색인이 모르는 폴더는 직접 열어 확인했을 때만 비었다고 합니다.
    func testFileCountIsZeroOnlyWhenConfirmed() async {
        let viewModel = BrowserViewModel()
        let unknown = await viewModel.fileCount(inFolder: "/새 폴더")
        XCTAssertNil(unknown)
        viewModel.folderLoadStates["/새 폴더"] = .loaded
        let confirmed = await viewModel.fileCount(inFolder: "/새 폴더")
        XCTAssertEqual(confirmed, 0)

        // 색인은 비었다고 해도 화면이 파일을 알고 있으면 그 말을 쓰지 않습니다.
        var actions = BrowserActions.mock
        actions.fileCount = { _ in 0 }
        let stale = BrowserViewModel(actions: actions)
        stale.folderLoadStates["/사진"] = .loaded
        let count = await stale.fileCount(inFolder: "/사진")
        XCTAssertNil(count)
    }
}
