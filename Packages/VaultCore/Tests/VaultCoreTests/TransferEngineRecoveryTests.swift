import Foundation
import VaultCore
import XCTest

/// 멈추거나 끊긴 전송이 다시 이어지는지 확인합니다.
final class TransferEngineRecoveryTests: XCTestCase {
    func testSystemCancelledRequestIsRetried() async {
        let probe = TransferProbe()
        let executor = makeProbeExecutor(probe: probe) { _, call in
            if call == 1 {
                throw CancellationError()
            }
        }
        let engine = TransferEngine(executor: executor, sleeper: instantSleeper)
        await engine.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "a")]))
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
    }

    func testResumingOneItemLeavesRestOfPausedBatchPaused() async {
        let probe = TransferProbe()
        let engine = TransferEngine(executor: makeProbeExecutor(probe: probe), sleeper: instantSleeper)
        await engine.pauseAll()
        await engine.enqueue(batch: makeTransferBatch(items: [
            makeTransferItem(id: "a", state: .paused),
            makeTransferItem(id: "b"),
        ]))
        await engine.pause(batchID: "batch")
        await engine.resumeAll()
        await engine.resume(itemID: "a")
        let finished = await waitUntil { await engine.snapshot().batches.first?.items.first?.state == .done }
        XCTAssertTrue(finished)
        let states = await engine.snapshot().batches.first?.items.map(\.state)
        XCTAssertEqual(states, [.done, .paused])
    }

    func testResumeAllAfterRestartRevivesPausedItems() async throws {
        let storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("transfer-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("queue.json")
        defer { try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent()) }
        let store = JSONTransferQueueStore(fileURL: storeURL)
        let probe = TransferProbe()
        let gate = AsyncTestGate()
        let first = TransferEngine(
            executor: makeProbeExecutor(probe: probe, gate: gate),
            store: store,
            sleeper: instantSleeper
        )
        await first.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "a")]))
        let started = await waitUntil { await probe.callCount(id: "a") == 1 }
        XCTAssertTrue(started)
        await first.pauseAll()

        let second = TransferEngine(executor: makeProbeExecutor(probe: probe), store: store, sleeper: instantSleeper)
        try await second.restore()
        await second.resumeAll()
        let finished = await waitUntil { await second.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        await gate.release()
    }
}
