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
}
