import Foundation
import VaultCore
import VaultUI
import XCTest

@MainActor
final class BrowserViewModelFolderLoadTests: XCTestCase {
    private let folder = VaultBrowserItem(
        id: "folder-1",
        name: "사진",
        isDirectory: true,
        parentID: "root-1",
        path: "/사진"
    )
    private let child = VaultBrowserItem(
        id: "file-1",
        name: "여행.jpg",
        isDirectory: false,
        size: 10,
        parentID: "folder-1",
        path: "/사진/여행.jpg"
    )

    func testLoadFolderDirectlyShowsChildrenWithoutFullListing() async {
        let expectedChild = child
        var actions = BrowserActions.mock
        actions.isLiveDataSource = true
        actions.loadFolderItems = { folderID, path in
            XCTAssertEqual(folderID, "folder-1")
            XCTAssertEqual(path, "/사진")
            return [expectedChild]
        }
        let viewModel = BrowserViewModel(items: [folder], actions: actions)
        viewModel.navigate(to: "/사진")
        XCTAssertTrue(viewModel.currentItems.isEmpty)

        await viewModel.loadFolderDirectly(path: "/사진")
        XCTAssertEqual(viewModel.currentItems.map(\.id), ["file-1"])
        XCTAssertEqual(viewModel.folderLoadStates["/사진"], .loaded)
        XCTAssertNil(viewModel.errorMessage)
        // 전체 목록의 부분 결과가 이 폴더를 아직 모르더라도 유지합니다.
        let merged = viewModel.mergingDirectFolderItems(into: [folder])
        XCTAssertEqual(Set(merged.map(\.id)), ["folder-1", "file-1"])
    }

    func testLoadedEmptyFolderShowsEmptyInsteadOfLoading() async {
        var actions = BrowserActions.mock
        actions.isLiveDataSource = true
        actions.loadFolderItems = { _, _ in [] }
        let viewModel = BrowserViewModel(items: [folder], actions: actions)
        viewModel.navigate(to: "/사진")

        await viewModel.loadFolderDirectly(path: "/사진")
        XCTAssertEqual(viewModel.emptyFolderState, .empty)
    }

    func testLoadFolderDirectlyFailureShowsRetryState() async {
        struct LoadFailure: Error, LocalizedError {
            var errorDescription: String? {
                "폴더를 불러오지 못했어요."
            }
        }
        var actions = BrowserActions.mock
        actions.isLiveDataSource = true
        actions.loadFolderItems = { _, _ in throw LoadFailure() }
        let viewModel = BrowserViewModel(items: [folder], actions: actions)
        viewModel.navigate(to: "/사진")

        await viewModel.loadFolderDirectly(path: "/사진")
        XCTAssertEqual(viewModel.emptyFolderState, .failed)
        XCTAssertEqual(viewModel.errorMessage, "폴더를 불러오지 못했어요.")
        XCTAssertEqual(viewModel.allItems.map(\.id), ["folder-1"])
    }
}
