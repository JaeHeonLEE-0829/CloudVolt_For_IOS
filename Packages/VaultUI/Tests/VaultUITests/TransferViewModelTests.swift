import Foundation
import VaultCore
import VaultUI
import XCTest

@MainActor
final class TransferViewModelTests: XCTestCase {
    func testMockRefreshShowsBatchesConflictAndMiniBar() async {
        let viewModel = TransferViewModel()
        await viewModel.refresh()

        XCTAssertEqual(viewModel.snapshot.batches.count, 2)
        XCTAssertNotNil(viewModel.conflictItem)
        XCTAssertEqual(viewModel.conflictItem?.name, "보고서.pdf")
        XCTAssertTrue(viewModel.showsConflictDialog)
        XCTAssertTrue(viewModel.miniBarState.isVisible)
        XCTAssertGreaterThan(viewModel.miniBarState.remainingCount, 0)
        XCTAssertLessThanOrEqual(viewModel.activeItems.count, 32)
        XCTAssertGreaterThan(viewModel.overallProgress, 0)
        XCTAssertLessThan(viewModel.overallProgress, 1)
    }

    func testResolveConflictSkipClearsAsking() async {
        let viewModel = TransferViewModel()
        await viewModel.refresh()
        await viewModel.resolveConflict(policy: .skip)

        XCTAssertNil(viewModel.conflictItem)
        XCTAssertFalse(viewModel.showsConflictDialog)
        let skipped = viewModel.snapshot.batches
            .flatMap(\.items)
            .first { $0.id == "mock-download-conflict" }
        XCTAssertEqual(skipped?.state, .skipped)
    }

    func testDismissConflictKeepsAskingItem() async {
        let viewModel = TransferViewModel()
        await viewModel.refresh()
        viewModel.dismissConflictDialog()
        await viewModel.refresh()

        XCTAssertFalse(viewModel.showsConflictDialog)
        XCTAssertNotNil(viewModel.conflictItem)
        viewModel.presentConflictDialog()
        XCTAssertTrue(viewModel.showsConflictDialog)
    }

    func testPauseAllAndResumeAll() async {
        let viewModel = TransferViewModel()
        await viewModel.refresh()
        await viewModel.pauseAll()
        XCTAssertTrue(viewModel.snapshot.isPaused)
        await viewModel.resumeAll()
        XCTAssertFalse(viewModel.snapshot.isPaused)
    }

    func testItemActionsAndRetryFailed() async {
        let viewModel = TransferViewModel()
        await viewModel.refresh()

        await viewModel.pause(itemID: "mock-upload-photo")
        var photo = viewModel.snapshot.batches.flatMap(\.items)
            .first { $0.id == "mock-upload-photo" }
        XCTAssertEqual(photo?.state, .paused)

        await viewModel.resume(itemID: "mock-upload-photo")
        photo = viewModel.snapshot.batches.flatMap(\.items)
            .first { $0.id == "mock-upload-photo" }
        XCTAssertEqual(photo?.state, .running)

        await viewModel.retryFailed()
        let failed = viewModel.snapshot.batches.flatMap(\.items)
            .first { $0.id == "mock-download-failed" }
        XCTAssertNotEqual(failed?.state, .failed)
    }

    func testMoveToFrontAndClearCompleted() async {
        let viewModel = TransferViewModel()
        await viewModel.refresh()
        await viewModel.moveToFront(itemID: "mock-upload-video")
        // 엔진은 표시 순서가 아니라 실행 우선순위를 올립니다.
        let video = viewModel.snapshot.batches.flatMap(\.items)
            .first { $0.id == "mock-upload-video" }
        XCTAssertEqual(video?.priority, .high)

        await viewModel.clearCompleted()
        let done = viewModel.snapshot.batches.flatMap(\.items)
            .first { $0.id == "mock-upload-done" }
        XCTAssertNil(done)
    }

    func testPerfLevelAndRateLimits() async {
        let viewModel = TransferViewModel()
        await viewModel.refresh()
        await viewModel.setPerfLevel(.fast)
        XCTAssertEqual(viewModel.perfLevel, .fast)

        await viewModel.setRateLimit(direction: .upload, megabytesPerSecond: 2.5)
        XCTAssertEqual(viewModel.uploadLimitMegabytesPerSecond, 2.5)
        XCTAssertNil(viewModel.downloadLimitMegabytesPerSecond)

        await viewModel.setRateLimit(direction: .upload, megabytesPerSecond: nil)
        XCTAssertNil(viewModel.uploadLimitMegabytesPerSecond)

        for value in [0, 1e-7, 1e30] {
            viewModel.dismissError()
            await viewModel.setRateLimit(direction: .download, megabytesPerSecond: value)
            XCTAssertNotNil(viewModel.errorMessage)
            XCTAssertNil(viewModel.downloadLimitMegabytesPerSecond)
        }
    }

    func testEtaTextFormatting() {
        XCTAssertEqual(TransferViewModel.etaText(for: nil), "남은 시간 계산 중")
        XCTAssertEqual(TransferViewModel.etaText(for: 0), "남은 시간 계산 중")
        XCTAssertEqual(TransferViewModel.etaText(for: 30), "약 30초 남음")
        XCTAssertEqual(TransferViewModel.etaText(for: 180), "약 3분 남음")
        XCTAssertEqual(TransferViewModel.etaText(for: 5_400), "약 1시간 30분 남음")
        XCTAssertEqual(TransferViewModel.etaText(for: 7_200), "약 2시간 남음")
    }

    func testPollingStartStop() async {
        let viewModel = TransferViewModel()
        var reportedBatchCount = 0
        viewModel.onRefresh = { reportedBatchCount = $0.batches.count }
        viewModel.startPolling()
        XCTAssertTrue(viewModel.isPolling)
        viewModel.startPolling()
        XCTAssertTrue(viewModel.isPolling)
        // 폴링이 최소 한 번은 스냅샷을 채우는지 기다립니다.
        for _ in 0 ..< 50 where viewModel.snapshot.batches.isEmpty {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(viewModel.snapshot.batches.isEmpty)
        XCTAssertEqual(reportedBatchCount, viewModel.snapshot.batches.count)
        viewModel.stopPolling()
        XCTAssertFalse(viewModel.isPolling)
    }
}
