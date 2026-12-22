import Foundation
import VaultCore
import VaultUI
import XCTest

/// 선택 모드 안전장치 테스트입니다(이슈 #24, #16).
@MainActor
final class BrowserSelectionSafetyTests: XCTestCase {
    /// 이슈 #24: 삭제 버튼은 확인을 기다리기만 하고, 확인해야 삭제 요청이 생깁니다.
    func testDeleteWaitsForConfirmation() throws {
        let viewModel = BrowserViewModel()
        let item = try XCTUnwrap(viewModel.currentItems.first { !$0.isDirectory })
        viewModel.askToDelete(items: [item])
        XCTAssertEqual(viewModel.deleteConfirmationItems.map(\.id), [item.id])
        XCTAssertTrue(viewModel.pendingDeletions.pending.isEmpty)

        let deletion = viewModel.confirmPendingDelete()
        XCTAssertEqual(deletion?.items.map(\.id), [item.id])
        XCTAssertTrue(viewModel.deleteConfirmationItems.isEmpty)
        XCTAssertEqual(viewModel.pendingDeletions.pending.count, 1)
    }

    /// 이슈 #24: 확인 창에서 취소하면 아무것도 지우지 않습니다.
    func testCancelledDeleteRemovesNothing() throws {
        let viewModel = BrowserViewModel()
        let item = try XCTUnwrap(viewModel.currentItems.first)
        viewModel.askToDelete(items: [item])
        viewModel.cancelPendingDelete()
        XCTAssertTrue(viewModel.deleteConfirmationItems.isEmpty)
        XCTAssertNil(viewModel.confirmPendingDelete())
        XCTAssertTrue(viewModel.pendingDeletions.pending.isEmpty)
    }

    /// 이슈 #16: 전체 해제는 선택만 비우고 선택 모드는 유지합니다.
    func testDeselectAllKeepsSelectionMode() {
        let viewModel = BrowserViewModel()
        viewModel.selectAllCurrent()
        XCTAssertFalse(viewModel.selection.isEmpty)
        viewModel.deselectAll()
        XCTAssertTrue(viewModel.selection.isEmpty)
        XCTAssertTrue(viewModel.selection.isSelectionMode)
    }

    /// 이슈 #27 리뷰: 테스트용 뷰 모델은 기기 저장값을 읽거나 쓰지 않습니다.
    func testDefaultViewModelDoesNotPersistPreferences() {
        let first = BrowserViewModel()
        first.preferences.folderPreviewsEnabled = false
        let second = BrowserViewModel()
        XCTAssertEqual(second.preferences, BrowserDisplayPreferences())
    }

    /// 즐겨찾기는 앱을 다시 켜도 남아 있어야 합니다.
    func testFavoritesSurviveRelaunch() async throws {
        let keys = ["browser.favorites", BrowserDisplayPreferences.storageKey]
        let saved = keys.map { UserDefaults.standard.data(forKey: $0) }
        defer {
            for (key, data) in zip(keys, saved) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
        UserDefaults.standard.removeObject(forKey: "browser.favorites")

        let first = BrowserViewModel(persistsPreferences: true)
        let item = try XCTUnwrap(first.currentItems.first)
        XCTAssertFalse(first.isFavorite(item))
        first.toggleFavorite(item)
        XCTAssertTrue(BrowserViewModel(persistsPreferences: true).isFavorite(item))
        XCTAssertFalse(BrowserViewModel().isFavorite(item))

        // 로그아웃하면 파일 이름이 기기에 남지 않게 지웁니다.
        _ = first.requestDelete(items: [item])
        first.clearItems()
        XCTAssertTrue(first.pendingDeletions.pending.isEmpty)
        await first.processExpiredDeletions()
        XCTAssertTrue(first.allItems.isEmpty)
        XCTAssertFalse(BrowserViewModel(persistsPreferences: true).isFavorite(item))
    }
}
