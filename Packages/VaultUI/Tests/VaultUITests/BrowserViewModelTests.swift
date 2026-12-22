// swiftlint:disable type_body_length
import Foundation
import VaultCore
import VaultUI
import XCTest

private final class FixedClock: BrowserClock, @unchecked Sendable {
    var date: Date

    init(date: Date) {
        self.date = date
    }

    func now() -> Date {
        date
    }
}

@MainActor
final class BrowserViewModelTests: XCTestCase {
    func testOpenFolderAndBreadcrumbNavigation() throws {
        let viewModel = BrowserViewModel()
        let photoFolder = try XCTUnwrap(viewModel.currentItems.first { $0.name == "사진" })
        viewModel.open(photoFolder)
        XCTAssertEqual(viewModel.currentPath, "/사진")
        XCTAssertEqual(viewModel.breadcrumbs.map(\.title), ["보관함", "사진"])
        XCTAssertEqual(Set(viewModel.currentItems.map(\.name)), ["여행 사진.jpg", "기록 영상.mp4"])
        viewModel.goBack()
        XCTAssertEqual(viewModel.currentPath, "/")
        viewModel.goForward()
        XCTAssertEqual(viewModel.currentPath, "/사진")
    }

    func testSidebarShowsSubfoldersOnlyUnderExpandedFolders() {
        let folders = ["/가", "/가/나", "/가/나/다", "/라"].map {
            VaultBrowserItem(id: $0, name: VaultPath.lastComponent(of: $0), isDirectory: true, path: $0)
        }
        let viewModel = BrowserViewModel(items: folders)
        func rows(_ expanded: Set<String>) -> [String] {
            viewModel.sidebarFolderRows(expanded: expanded).map { "\($0.depth)\($0.folder.name)" }
        }
        XCTAssertEqual(rows([]), ["0가", "0라"])
        XCTAssertEqual(rows(["/가"]), ["0가", "1나", "0라"])
        XCTAssertEqual(rows(["/가", "/가/나"]), ["0가", "1나", "2다", "0라"])
        // 위 폴더를 접으면 펼쳐 둔 아래 폴더도 함께 숨습니다.
        XCTAssertEqual(rows(["/가/나"]), ["0가", "0라"])
        XCTAssertTrue(viewModel.sidebarCanExpand(folders[0]))
        XCTAssertFalse(viewModel.sidebarCanExpand(folders[3]))
    }

    func testScrollAnchorReturnsToOpenedFolder() throws {
        let viewModel = BrowserViewModel()
        let photoFolder = try XCTUnwrap(viewModel.currentItems.first { $0.name == "사진" })
        viewModel.open(photoFolder)
        XCTAssertNil(viewModel.scrollAnchorItemID)
        viewModel.goBack()
        XCTAssertEqual(viewModel.scrollAnchorItemID, photoFolder.id)
        viewModel.goForward()
        viewModel.goUp()
        XCTAssertEqual(viewModel.scrollAnchorItemID, photoFolder.id)
        // 경로 줄과 홈 버튼으로 여러 단계를 올라와도 같습니다.
        viewModel.navigate(to: "/사진/여행/첫날")
        viewModel.navigate(to: VaultPath.root)
        XCTAssertEqual(viewModel.scrollAnchorItemID, photoFolder.id)
        viewModel.navigate(to: "/사진/여행")
        viewModel.goHome()
        XCTAssertEqual(viewModel.scrollAnchorItemID, photoFolder.id)
    }

    func testCreateFolderValidatesDuplicates() async {
        let viewModel = BrowserViewModel()
        await viewModel.createFolder(named: "새 폴더")
        XCTAssertTrue(viewModel.currentItems.contains { $0.name == "새 폴더" })
        await viewModel.createFolder(named: "새 폴더")
        XCTAssertNotNil(viewModel.errorMessage)
    }

    func testPendingDeleteUndoAndExpiry() async throws {
        let clock = FixedClock(date: Date(timeIntervalSince1970: 1_000))
        let viewModel = BrowserViewModel(clock: clock)
        let memo = try XCTUnwrap(viewModel.currentItems.first { $0.name == "메모.txt" })
        let deletion = viewModel.requestDelete(items: [memo])
        XCTAssertFalse(viewModel.currentItems.contains { $0.id == memo.id })
        viewModel.undoDelete(id: deletion.id)
        XCTAssertTrue(viewModel.currentItems.contains { $0.id == memo.id })

        _ = viewModel.requestDelete(items: [memo])
        clock.date = clock.date.addingTimeInterval(11)
        await viewModel.processExpiredDeletions()
        XCTAssertFalse(viewModel.allItems.contains { $0.id == memo.id })
    }

    /// 폴더를 지우면 안의 항목도 목록에서 빠지고, 지우지 못하면 모두 되돌아옵니다.
    func testExpiredFolderDeleteRemovesOrRestoresSubtree() async throws {
        let clock = FixedClock(date: Date(timeIntervalSince1970: 1_000))
        let viewModel = BrowserViewModel(clock: clock)
        let folder = try XCTUnwrap(viewModel.allItems.first { $0.path == "/사진" })
        _ = viewModel.requestDelete(items: [folder])
        clock.date = clock.date.addingTimeInterval(11)
        await viewModel.processExpiredDeletions()
        XCTAssertFalse(viewModel.allItems.contains { $0.path.hasPrefix("/사진") })

        var actions = BrowserActions.mock
        actions.trash = { _ in throw VaultNameError.empty }
        let failing = BrowserViewModel(actions: actions, clock: clock)
        _ = failing.requestDelete(items: [folder])
        clock.date = clock.date.addingTimeInterval(11)
        await failing.processExpiredDeletions()
        XCTAssertEqual(failing.allItems.count { $0.path.hasPrefix("/사진") }, 3)
        XCTAssertNotNil(failing.errorMessage)
    }

    func testMoveKeepBothRenamesOnConflict() async throws {
        let viewModel = BrowserViewModel()
        let memo = try XCTUnwrap(viewModel.allItems.first { $0.name == "메모.txt" })
        let plan = viewModel.movePlan(items: [memo], to: "/문서", policy: .keepBoth)
        XCTAssertEqual(plan.first?.action, .move(destinationName: "메모.txt"))
        await viewModel.move(items: [memo], to: "/문서", policy: .keepBoth)
        XCTAssertEqual(viewModel.allItems.first { $0.id == memo.id }?.path, "/문서/메모.txt")
    }

    func testFavoriteToggleAndHoverClamp() throws {
        let viewModel = BrowserViewModel()
        let memo = try XCTUnwrap(viewModel.currentItems.first { $0.name == "메모.txt" })
        viewModel.toggleFavorite(memo)
        XCTAssertTrue(viewModel.isFavorite(memo))
        viewModel.toggleFavorite(memo)
        XCTAssertFalse(viewModel.isFavorite(memo))

        viewModel.hoverPreviewSize = 50
        XCTAssertEqual(viewModel.hoverPreviewSize, 200)
        viewModel.hoverPreviewSize = 5_000
        XCTAssertEqual(viewModel.hoverPreviewSize, 1_000)
    }

    func testKindTintsMatchPRD() {
        XCTAssertEqual(VaultFileKind.image.tintHex, "#1F8A4C")
        XCTAssertEqual(VaultFileKind.video.tintHex, "#7A4FD0")
        XCTAssertEqual(VaultFileKind.archive.tintHex, "#A8690A")
        XCTAssertEqual(BrowserTab.allCases.count, 5)
    }

    // MARK: - 폴더 미리보기/드래그 선택/속성/다운로드

    func testFolderPreviewToggleAndFirstFourMedia() throws {
        let items = [
            VaultBrowserItem(id: "f", name: "사진", isDirectory: true, path: "/사진"),
            VaultBrowserItem(id: "1", name: "a.jpg", isDirectory: false, path: "/사진/a.jpg"),
            VaultBrowserItem(id: "2", name: "b.mp4", isDirectory: false, path: "/사진/b.mp4"),
            VaultBrowserItem(id: "3", name: "c.png", isDirectory: false, path: "/사진/c.png"),
            VaultBrowserItem(id: "4", name: "d.mov", isDirectory: false, path: "/사진/d.mov"),
            VaultBrowserItem(id: "5", name: "e.jpg", isDirectory: false, path: "/사진/e.jpg"),
            VaultBrowserItem(id: "6", name: "메모.txt", isDirectory: false, path: "/사진/메모.txt"),
        ]
        let viewModel = BrowserViewModel(items: items)
        let folder = try XCTUnwrap(items.first)
        XCTAssertEqual(
            viewModel.folderPreviewItems(for: folder).map(\.name),
            ["a.jpg", "b.mp4", "c.png", "d.mov"]
        )
        viewModel.preferences.folderPreviewsEnabled = false
        XCTAssertTrue(viewModel.folderPreviewItems(for: folder).isEmpty)
    }

    func testDragSelectionSelectsIntersectingItems() {
        let viewModel = BrowserViewModel()
        viewModel.selection.isSelectionMode = true
        let frames = viewModel.currentItems.enumerated().map { index, item in
            BrowserItemFrame(
                itemID: item.id,
                rect: BrowserSelectionRect(
                    x: Double(index) * 100,
                    y: 0,
                    width: 80,
                    height: 80
                )
            )
        }
        viewModel.beginDragSelection()
        viewModel.updateDragSelection(
            frames: frames,
            dragRect: BrowserSelectionRect(x: 0, y: 0, width: 150, height: 90)
        )
        XCTAssertEqual(viewModel.selection.count, 2)
        // 드래그를 되돌리면 겹치지 않는 항목은 선택에서 빠집니다.
        viewModel.updateDragSelection(
            frames: frames,
            dragRect: BrowserSelectionRect(x: 0, y: 0, width: 50, height: 90)
        )
        XCTAssertEqual(viewModel.selection.count, 1)
        viewModel.endDragSelection()
        XCTAssertTrue(viewModel.selection.isSelectionMode)
    }

    func testSelectionSummaryIncludesIndexAsOfAndKinds() throws {
        let asOf = Date(timeIntervalSince1970: 1_700_000_000)
        let viewModel = BrowserViewModel(indexAsOf: asOf)
        let photoFolder = try XCTUnwrap(viewModel.allItems.first { $0.name == "사진" })
        viewModel.toggleSelection(photoFolder)
        let summary = viewModel.selectionSummary
        XCTAssertEqual(summary.selectedItemCount, 1)
        XCTAssertEqual(summary.fileCount, 2)
        XCTAssertEqual(summary.folderCount, 1)
        XCTAssertEqual(summary.indexAsOf, asOf)
        XCTAssertEqual(summary.kindCounts[.image], 1)
        XCTAssertEqual(summary.kindCounts[.video], 1)
    }

    func testRecentDownloadRecordAndOpen() async throws {
        let opened = OpenedRecordBox()
        var actions = BrowserActions.mock
        actions.openDownloadLocation = { record in
            opened.record = record
            return true
        }
        let viewModel = BrowserViewModel(actions: actions)
        let memo = try XCTUnwrap(viewModel.allItems.first { $0.name == "메모.txt" })
        XCTAssertNil(viewModel.recentDownload(for: memo))
        viewModel.recordDownload(
            item: memo,
            locationDisplay: "파일 앱 > 다운로드",
            localPath: "/tmp/다운로드/메모.txt"
        )
        let record = try XCTUnwrap(viewModel.recentDownload(for: memo))
        XCTAssertTrue(record.canOpen)
        XCTAssertEqual(
            viewModel.allItems.first { $0.id == memo.id }?.lastDownloadLocation,
            "파일 앱 > 다운로드"
        )
        await viewModel.openRecentDownload(for: memo)
        XCTAssertEqual(opened.record?.itemID, memo.id)
        XCTAssertNil(viewModel.errorMessage)
    }

    // MARK: - 충돌 다이얼로그와 대량 작업

    func testMoveConflictWaitsForUserChoiceKeepBoth() async throws {
        let items = [
            VaultBrowserItem(id: "src", name: "보고서.pdf", isDirectory: false, path: "/보고서.pdf"),
            VaultBrowserItem(id: "dst-folder", name: "문서", isDirectory: true, path: "/문서"),
            VaultBrowserItem(
                id: "dst",
                name: "보고서.pdf",
                isDirectory: false,
                path: "/문서/보고서.pdf"
            ),
        ]
        let viewModel = BrowserViewModel(items: items)
        let source = try XCTUnwrap(items.first)
        viewModel.requestMoveOrCopy(items: [source], to: "/문서", operation: .move)
        // 충돌이 있으면 자동으로 옮기지 않고 선택을 기다립니다.
        let pending = try XCTUnwrap(viewModel.pendingMoveConflict)
        XCTAssertEqual(pending.conflictEntries.first?.destinationName, "보고서 (1).pdf")
        XCTAssertFalse(pending.hasFolderMerge)
        XCTAssertEqual(viewModel.allItems.first { $0.id == "src" }?.path, "/보고서.pdf")

        viewModel.resolvePendingMoveConflict(policy: .keepBoth)
        try await waitUntil { viewModel.moveJob?.state == .completed }
        XCTAssertEqual(
            viewModel.allItems.first { $0.id == "src" }?.path,
            "/문서/보고서 (1).pdf"
        )
        // 기존 항목은 그대로 남아 있습니다.
        XCTAssertEqual(viewModel.allItems.first { $0.id == "dst" }?.path, "/문서/보고서.pdf")
    }

    func testFolderMergeConflictMergesChildrenWithoutOverwrite() async throws {
        let items = [
            VaultBrowserItem(id: "src-folder", name: "사진", isDirectory: true, path: "/사진"),
            VaultBrowserItem(id: "src-a", name: "a.jpg", isDirectory: false, path: "/사진/a.jpg"),
            VaultBrowserItem(id: "src-b", name: "b.jpg", isDirectory: false, path: "/사진/b.jpg"),
            VaultBrowserItem(id: "dst-root", name: "백업", isDirectory: true, path: "/백업"),
            VaultBrowserItem(
                id: "dst-folder",
                name: "사진",
                isDirectory: true,
                path: "/백업/사진"
            ),
            VaultBrowserItem(
                id: "dst-a",
                name: "a.jpg",
                isDirectory: false,
                path: "/백업/사진/a.jpg"
            ),
        ]
        let viewModel = BrowserViewModel(items: items)
        let source = try XCTUnwrap(items.first)
        viewModel.requestMoveOrCopy(items: [source], to: "/백업", operation: .move)
        let pending = try XCTUnwrap(viewModel.pendingMoveConflict)
        XCTAssertTrue(pending.hasFolderMerge)
        viewModel.resolvePendingMoveConflict(policy: .merge)
        try await waitUntil { viewModel.moveJob?.state == .completed }
        XCTAssertNil(viewModel.allItems.first { $0.id == "src-folder" })
        XCTAssertEqual(
            viewModel.allItems.first { $0.id == "src-a" }?.path,
            "/백업/사진/a (1).jpg"
        )
        XCTAssertEqual(
            viewModel.allItems.first { $0.id == "src-b" }?.path,
            "/백업/사진/b.jpg"
        )
        XCTAssertEqual(viewModel.allItems.first { $0.id == "dst-a" }?.path, "/백업/사진/a.jpg")
    }

    func testCopyDuplicatesSubtreeWithNewIDs() async throws {
        let viewModel = BrowserViewModel()
        let photoFolder = try XCTUnwrap(viewModel.allItems.first { $0.name == "사진" })
        await viewModel.copy(items: [photoFolder], to: "/", policy: .keepBoth)
        let copies = viewModel.allItems.filter { $0.path.hasPrefix("/사진 (1)") }
        XCTAssertEqual(copies.count, 3)
        XCTAssertTrue(copies.allSatisfy { $0.id != photoFolder.id })
        XCTAssertEqual(viewModel.moveJob?.state, .completed)
        // 원본은 그대로입니다.
        XCTAssertNotNil(viewModel.allItems.first { $0.path == "/사진/여행 사진.jpg" })
    }

    func testMoveJobPauseAndResume() async throws {
        let gate = MoveGate()
        var actions = BrowserActions.mock
        actions.move = { items, _, _ in
            await gate.waitIfFirst(items.first?.id)
        }
        let items = [
            VaultBrowserItem(id: "1", name: "a.txt", isDirectory: false, path: "/a.txt"),
            VaultBrowserItem(id: "2", name: "b.txt", isDirectory: false, path: "/b.txt"),
            VaultBrowserItem(id: "dst", name: "대상", isDirectory: true, path: "/대상"),
        ]
        let viewModel = BrowserViewModel(items: items, actions: actions)
        viewModel.requestMoveOrCopy(
            items: Array(items.prefix(2)),
            to: "/대상",
            operation: .move
        )
        try await waitUntil { gate.entered }
        viewModel.pauseMoveJob()
        gate.release()
        // 처리 중인 항목까지만 마치고 멈춥니다.
        try await waitUntil {
            viewModel.moveJob?.state == .paused && viewModel.moveJob?.doneCount == 1
        }
        XCTAssertEqual(viewModel.moveJob?.remainingCount, 1)
        // 멈춘 작업이 있으면 새 작업으로 바꿔치기하지 않습니다.
        viewModel.requestMoveOrCopy(items: [items[1]], to: "/대상", operation: .copy)
        XCTAssertEqual(viewModel.moveJob?.operation, .move)
        XCTAssertNotNil(viewModel.errorMessage)
        viewModel.dismissError()
        XCTAssertEqual(viewModel.allItems.first { $0.id == "1" }?.path, "/대상/a.txt")
        XCTAssertEqual(viewModel.allItems.first { $0.id == "2" }?.path, "/b.txt")

        viewModel.resumeMoveJob()
        try await waitUntil { viewModel.moveJob?.state == .completed }
        XCTAssertEqual(viewModel.moveJob?.progress, 1)
        XCTAssertEqual(viewModel.allItems.first { $0.id == "2" }?.path, "/대상/b.txt")
    }

    func testRefreshItemsReplacesMockWithLiveItems() async {
        // 목 기본값은 샘플 배너 대상이고, 실연동 액션은 아닙니다.
        XCTAssertTrue(BrowserViewModel().showsSampleDataBanner)
        XCTAssertTrue(SearchViewModel().showsSampleDataBanner)
        XCTAssertTrue(TrashViewModel().showsSampleDataBanner)
        XCTAssertTrue(TransferViewModel().showsSampleDataBanner)

        let liveItems = [
            VaultBrowserItem(
                id: "drive-1",
                name: "실제 문서.txt",
                isDirectory: false,
                size: 10,
                parentID: "root-1",
                path: "/실제 문서.txt"
            ),
        ]
        var actions = BrowserActions.mock
        actions.isLiveDataSource = true
        actions.loadItems = { liveItems }
        let viewModel = BrowserViewModel(items: [], actions: actions)
        XCTAssertFalse(viewModel.showsSampleDataBanner)
        XCTAssertTrue(viewModel.allItems.isEmpty)

        await viewModel.refreshItems()
        XCTAssertEqual(viewModel.allItems.map(\.id), ["drive-1"])
        XCTAssertTrue(viewModel.hasLoadedLiveItems)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testRefreshItemsFailureKeepsItemsAndShowsError() async {
        struct LoadFailure: Error, LocalizedError {
            var errorDescription: String? {
                "보관함을 불러오지 못했어요."
            }
        }
        var actions = BrowserActions.mock
        actions.isLiveDataSource = true
        actions.loadItems = { throw LoadFailure() }
        let existing = [
            VaultBrowserItem(
                id: "drive-1",
                name: "기존.txt",
                isDirectory: false,
                path: "/기존.txt"
            ),
        ]
        let viewModel = BrowserViewModel(items: existing, actions: actions)
        await viewModel.refreshItems()
        XCTAssertEqual(viewModel.allItems.map(\.id), ["drive-1"])
        XCTAssertEqual(viewModel.errorMessage, "보관함을 불러오지 못했어요.")
        XCTAssertFalse(viewModel.hasLoadedLiveItems)
    }

    /// 즐겨찾기에서 연 폴더는 탐색의 맨 위가 되어, 하위 폴더에서는 한 단계씩 위로
    /// 올라가고 맨 위에서는 보관함의 이전 위치가 아니라 즐겨찾기로 돌아갑니다.
    func testFavoriteFolderEntryGoesUpOneFolderThenBackToFavorites() {
        let folder = VaultBrowserItem(id: "trip", name: "여행", isDirectory: true, path: "/사진/여행")
        let day = VaultBrowserItem(id: "day", name: "첫날", isDirectory: true, path: "/사진/여행/첫날")
        let photo = VaultBrowserItem(id: "trip-photo", name: "a.jpg", isDirectory: false, path: "/사진/여행/첫날/a.jpg")
        let viewModel = BrowserViewModel(items: [folder, day, photo])
        // 보관함에서는 다른 폴더를 보고 있었습니다.
        viewModel.navigate(to: "/문서")
        viewModel.openFromFavorites(path: folder.path)
        XCTAssertEqual(viewModel.currentPath, "/사진/여행")
        XCTAssertEqual(viewModel.backAction, .favorites)
        XCTAssertEqual(viewModel.backDestinationTitle, "즐겨찾기")
        // 위쪽 폴더는 경로 메뉴에서 그대로 고를 수 있습니다.
        XCTAssertEqual(viewModel.breadcrumbs.map(\.title), ["보관함", "사진", "여행"])

        viewModel.open(day)
        XCTAssertEqual(viewModel.currentPath, "/사진/여행/첫날")
        XCTAssertEqual(viewModel.backAction, .back)
        XCTAssertEqual(viewModel.backDestinationTitle, "여행")

        viewModel.goBack()
        XCTAssertEqual(viewModel.currentPath, "/사진/여행")
        XCTAssertEqual(viewModel.backAction, .favorites)

        // 보관함 탭을 떠나면 보관함의 이전 위치로 돌아가는 뒤로 가기로 돌아옵니다.
        viewModel.endFavoritesEntry()
        XCTAssertEqual(viewModel.backAction, .back)
        XCTAssertEqual(viewModel.backDestinationTitle, "문서")
    }

    func testFavoriteOriginalJumpSelectsItemAndReturnsToFavorites() {
        let viewModel = BrowserViewModel()
        viewModel.navigate(to: "/문서")
        viewModel.jumpFromFavorites(to: SearchJumpTarget(itemID: "mock-memo", folderPath: "/", itemName: "메모.txt"))
        XCTAssertEqual(viewModel.currentPath, "/")
        XCTAssertTrue(viewModel.selection.isSelected("mock-memo"))
        XCTAssertFalse(viewModel.selection.isSelectionMode)
        XCTAssertEqual(viewModel.backAction, .favorites)
    }

    private func waitUntil(
        timeoutSeconds: Double = 5,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition() {
            if Date() > deadline {
                XCTFail("조건이 시간 안에 충족되지 않았어요.")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// 다운로드 열기 호출을 기록하는 상자입니다.
private final class OpenedRecordBox: @unchecked Sendable {
    var record: RecentDownloadRecord?
}

/// 첫 항목 이동을 붙잡아 멈추기/재개를 검증하는 게이트입니다.
private final class MoveGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var entered = false

    func waitIfFirst(_ itemID: String?) async {
        guard itemID == "1" else {
            return
        }
        await withCheckedContinuation { continuation in
            lock.lock()
            entered = true
            if released {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func release() {
        lock.lock()
        released = true
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

// swiftlint:enable type_body_length
