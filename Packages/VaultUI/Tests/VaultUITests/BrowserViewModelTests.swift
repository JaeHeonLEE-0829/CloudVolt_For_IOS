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
        XCTAssertEqual(BrowserTab.allCases.count, 4)
    }
}
