import Foundation
import VaultAppleAdapters
import VaultCore
import XCTest

/// 순수 로직만 검증합니다. Apple 전용 어댑터는 가드 밖에서 다루지 않아
/// Linux에서도 이 테스트가 컴파일·실행됩니다.
final class TransferBackgroundAdapterTests: XCTestCase {
    private func makeItem(
        id: String,
        name: String,
        totalBytes: Int64,
        transferredBytes: Int64,
        state: TransferItemState
    ) -> TransferItem {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return TransferItem(
            id: id,
            batchID: "batch-upload",
            direction: .upload,
            name: name,
            relativePath: "/\(name)",
            isDirectory: false,
            totalBytes: totalBytes,
            transferredBytes: transferredBytes,
            state: state,
            priority: .normal,
            attemptCount: 0,
            errorMessage: nil,
            createdAt: now,
            completedAt: state == .done ? now : nil
        )
    }

    private func makeSnapshot() -> TransferQueueSnapshot {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let upload = TransferBatch(
            id: "batch-upload",
            direction: .upload,
            title: "사진 올리기",
            state: .running,
            items: [
                makeItem(
                    id: "item-1", name: "사진.jpg", totalBytes: 1_000,
                    transferredBytes: 250, state: .running
                ),
                makeItem(
                    id: "item-2", name: "영상.mov", totalBytes: 3_000,
                    transferredBytes: 0, state: .waiting
                ),
                makeItem(
                    id: "item-3", name: "메모.txt", totalBytes: 0,
                    transferredBytes: 0, state: .done
                ),
            ],
            createdAt: now
        )
        return TransferQueueSnapshot(
            batches: [upload],
            perfLevel: .normal,
            uploadLimitBytesPerSecond: nil,
            downloadLimitBytesPerSecond: nil,
            isPaused: false
        )
    }

    func testLiveActivityStateDerivation() {
        let state = TransferLiveActivityState(
            snapshot: makeSnapshot(),
            etaSeconds: 180
        )
        XCTAssertEqual(state.batchTitle, "사진 올리기")
        XCTAssertEqual(state.direction, .upload)
        XCTAssertEqual(state.totalBytes, 4_000)
        XCTAssertEqual(state.transferredBytes, 250)
        XCTAssertEqual(state.progress, 0.0625, accuracy: 0.000_1)
        XCTAssertEqual(state.progressPercentText, "6%")
        XCTAssertEqual(state.remainingFileCount, 2)
        XCTAssertEqual(state.etaSeconds, 180)
        XCTAssertTrue(state.hasRemainingWork)
        // activeItems 파생은 코어 몫이라 개수 상한만 확인합니다.
        XCTAssertLessThanOrEqual(state.activeFileCount, 32)
    }

    func testLiveActivityStateEmptySnapshot() {
        let empty = TransferQueueSnapshot(
            batches: [],
            perfLevel: .normal,
            uploadLimitBytesPerSecond: nil,
            downloadLimitBytesPerSecond: nil,
            isPaused: false
        )
        let state = TransferLiveActivityState(snapshot: empty)
        XCTAssertEqual(state.batchTitle, "전송")
        XCTAssertEqual(state.progress, 0)
        XCTAssertEqual(state.progressPercentText, "0%")
        XCTAssertFalse(state.hasRemainingWork)
    }

    func testLiveActivityStateClampsProgress() {
        let state = TransferLiveActivityState(
            batchTitle: "테스트",
            direction: .download,
            progress: 1.4,
            transferredBytes: -5,
            totalBytes: 100,
            activeFileCount: 99,
            remainingFileCount: -1
        )
        XCTAssertEqual(state.progress, 1)
        XCTAssertEqual(state.progressPercentText, "100%")
        XCTAssertEqual(state.transferredBytes, 0)
        XCTAssertEqual(state.activeFileCount, 32)
        XCTAssertEqual(state.remainingFileCount, 0)
    }

    func testLiveActivityStateCodableRoundTrip() throws {
        let state = TransferLiveActivityState(
            snapshot: makeSnapshot(),
            etaSeconds: 42
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(TransferLiveActivityState.self, from: data)
        XCTAssertEqual(decoded, state)
    }

    func testNoopAdaptersAndFixedMonitor() async {
        let scheduler = NoopTransferBackgroundScheduler()
        scheduler.scheduleContinuation()
        scheduler.cancelContinuation()

        let controller = NoopTransferLiveActivityController()
        let state = TransferLiveActivityState(snapshot: makeSnapshot())
        await controller.start(state: state)
        await controller.update(state: state)
        await controller.end(state: state)

        let monitor = FixedTransferNetworkMonitor(state: .constrained)
        let networkState = await monitor.currentState()
        XCTAssertEqual(networkState, .constrained)
        XCTAssertEqual(networkState.koreanTitle, "제약된 연결")
    }

    func testBackgroundTaskIdentifier() {
        XCTAssertEqual(
            TransferBackgroundRegistration.taskIdentifier,
            "local.cloudvault.transfer-continuation"
        )
    }
}
