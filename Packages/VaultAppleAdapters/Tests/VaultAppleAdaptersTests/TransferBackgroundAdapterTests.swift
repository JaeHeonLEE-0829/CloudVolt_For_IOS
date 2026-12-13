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

    func testCoordinatorStartsUpdatesAndEnds() async {
        let controller = RecordingLiveActivityController()
        let scheduler = RecordingBackgroundScheduler()
        let coordinator = TransferLiveActivityCoordinator(
            controller: controller,
            scheduler: scheduler
        )
        let running = TransferLiveActivityState(snapshot: makeSnapshot())
        await coordinator.apply(state: running)
        await coordinator.apply(state: running)
        let activeWhileRunning = await coordinator.isActive
        XCTAssertTrue(activeWhileRunning)

        let done = TransferLiveActivityState(
            batchTitle: "사진 올리기",
            direction: .upload,
            progress: 1,
            transferredBytes: 4_000,
            totalBytes: 4_000,
            activeFileCount: 0,
            remainingFileCount: 0
        )
        await coordinator.apply(state: done)
        // 이미 끝난 뒤의 완료 상태는 다시 end를 호출하지 않습니다.
        await coordinator.apply(state: done)
        let activeAfterDone = await coordinator.isActive
        XCTAssertFalse(activeAfterDone)

        let events = await controller.events
        XCTAssertEqual(events, ["start", "update", "end"])
        XCTAssertEqual(scheduler.scheduleCount, 2)
        XCTAssertEqual(scheduler.cancelCount, 2)
    }

    func testCoordinatorApplySnapshot() async {
        let controller = RecordingLiveActivityController()
        let scheduler = RecordingBackgroundScheduler()
        let coordinator = TransferLiveActivityCoordinator(
            controller: controller,
            scheduler: scheduler
        )
        await coordinator.apply(snapshot: makeSnapshot(), etaSeconds: 60)
        let events = await controller.events
        XCTAssertEqual(events, ["start"])
        XCTAssertEqual(scheduler.scheduleCount, 1)
    }

    func testBackgroundTaskIdentifier() {
        XCTAssertEqual(
            TransferBackgroundRegistration.taskIdentifier,
            "local.cloudvault.transfer-continuation"
        )
    }
}

/// 코디네이터 호출 순서를 기록하는 목 컨트롤러입니다.
private actor RecordingLiveActivityController: TransferLiveActivityControlling {
    private(set) var events: [String] = []

    func start(state _: TransferLiveActivityState) async {
        events.append("start")
    }

    func update(state _: TransferLiveActivityState) async {
        events.append("update")
    }

    func end(state _: TransferLiveActivityState) async {
        events.append("end")
    }
}

/// 예약·취소 횟수를 기록하는 목 스케줄러입니다.
private final class RecordingBackgroundScheduler: TransferBackgroundScheduling, @unchecked Sendable {
    private let lock = NSLock()
    private var schedules = 0
    private var cancels = 0

    var scheduleCount: Int {
        lock.withLock { schedules }
    }

    var cancelCount: Int {
        lock.withLock { cancels }
    }

    func scheduleContinuation() {
        lock.withLock { schedules += 1 }
    }

    func cancelContinuation() {
        lock.withLock { cancels += 1 }
    }
}
