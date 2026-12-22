import DriveClient
import Foundation
import VaultCore
@testable import VaultUI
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

    /// 열지 않은 폴더는 요청하지 않아야 합니다. 큰 보관함 전체를 읽으면 기기가 뜨거워집니다(#12).
    func testRefreshReadsOnlyRootAndOpenFolder() async {
        let requests = RequestLog()
        let viewModel = BrowserViewModel(items: [], actions: liveActions(requests))
        await viewModel.refreshItems()
        var paths = await requests.paths
        XCTAssertEqual(paths, ["/"])
        XCTAssertEqual(viewModel.currentItems.map(\.id), ["folder-1"])

        viewModel.navigate(to: "/사진")
        await viewModel.refreshItems()
        paths = await requests.paths
        XCTAssertEqual(paths, ["/", "/", "/사진"])
        XCTAssertEqual(viewModel.currentItems.map(\.id), ["file-1"])
    }

    func testJumpToUnknownFolderLoadsByPath() async {
        let requests = RequestLog()
        let viewModel = BrowserViewModel(items: [], actions: liveActions(requests))
        viewModel.navigate(to: "/사진")
        await viewModel.loadFolderDirectly(path: "/사진")
        XCTAssertEqual(viewModel.currentItems.map(\.id), ["file-1"])
    }

    /// 폴더를 불러온 뒤에 올라온 파일은 목록에 없어, 검색으로 이동해도 보이지 않았습니다.
    func testJumpToItemMissingFromLoadedFolderReloadsIt() async throws {
        let requests = RequestLog()
        let viewModel = BrowserViewModel(items: [folder], actions: liveActions(requests))
        viewModel.folderLoadStates["/사진"] = .loaded
        let target = SearchJumpTarget(itemID: child.id, folderPath: "/사진", itemName: child.name)
        viewModel.jump(to: target)
        for _ in 0 ..< 200 where viewModel.currentItems.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(viewModel.selectedItems.map(\.id), [child.id])

        // 이미 보이는 항목이면 다시 묻지 않습니다.
        viewModel.jump(to: target)
        try await Task.sleep(for: .milliseconds(50))
        let paths = await requests.paths
        XCTAssertEqual(paths, ["/사진"])
    }

    func testMoveIntoUnopenedFolderChecksConflictsFirst() async throws {
        let requests = RequestLog()
        let viewModel = BrowserViewModel(items: [folder], actions: liveActions(requests))
        let sameName = VaultBrowserItem(id: "other", name: "여행.jpg", isDirectory: false, path: "/여행.jpg")
        viewModel.requestMoveOrCopy(items: [sameName], to: "/사진", operation: .move)
        for _ in 0 ..< 200 where viewModel.pendingMoveConflict == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(viewModel.pendingMoveConflict, "열지 않은 폴더의 같은 이름도 먼저 물어봐야 합니다")
        XCTAssertNil(viewModel.moveJob)
    }

    func testTemporaryFailureReloadsByItselfWithoutAlert() async throws {
        let requests = RequestLog()
        let child = child
        var actions = BrowserActions.mock
        actions.isLiveDataSource = true
        actions.loadFolderItems = { _, path in
            await requests.add(path)
            if await requests.paths.count == 1 {
                throw DriveError.connectionInterrupted
            }
            return [child]
        }
        let viewModel = BrowserViewModel(items: [folder], actions: actions)
        viewModel.automaticReloadDelays = [.milliseconds(1)]
        viewModel.navigate(to: "/사진")
        await viewModel.loadFolderDirectly(path: "/사진")
        XCTAssertNil(viewModel.errorMessage)
        for _ in 0 ..< 200 where viewModel.folderLoadStates["/사진"] != .loaded {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(viewModel.currentItems.map(\.id), ["file-1"])
    }

    func testReconnectReloadsFailedFolder() async {
        let requests = RequestLog()
        var actions = liveActions(requests)
        let load = actions.loadFolderItems
        actions.loadFolderItems = { folderID, path in
            let isFirst = await requests.paths.isEmpty
            let items = try await load?(folderID, path) ?? []
            if isFirst {
                throw DriveError.networkUnavailable
            }
            return items
        }
        let viewModel = BrowserViewModel(items: [folder], actions: actions)
        viewModel.automaticReloadDelays = []
        viewModel.navigate(to: "/사진")
        await viewModel.loadFolderDirectly(path: "/사진")
        XCTAssertEqual(viewModel.emptyFolderState, .failed)
        await viewModel.reloadAfterReconnect()
        XCTAssertEqual(viewModel.currentItems.map(\.id), ["file-1"])
    }

    private actor RequestLog {
        private(set) var paths: [String] = []

        func add(_ path: String) {
            paths.append(path)
        }
    }

    private func liveActions(_ requests: RequestLog) -> BrowserActions {
        let folder = folder
        let child = child
        var actions = BrowserActions.mock
        actions.isLiveDataSource = true
        actions.loadFolderItems = { _, path in
            await requests.add(path)
            return path == "/" ? [folder] : [child]
        }
        return actions
    }
}
