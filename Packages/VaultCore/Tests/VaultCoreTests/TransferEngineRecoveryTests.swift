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

    func testRestartedItemWaitsForStoppedOne() async {
        let probe = TransferProbe()
        let gate = AsyncTestGate()
        let engine = TransferEngine(executor: makeProbeExecutor(probe: probe, gate: gate), sleeper: instantSleeper)
        await engine.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "a")]))
        _ = await waitUntil { await probe.callCount(id: "a") == 1 }
        await engine.pause(itemID: "a")
        await engine.resume(itemID: "a")
        try? await Task.sleep(nanoseconds: 100_000_000)
        let callsBeforeRelease = await probe.callCount(id: "a")
        XCTAssertEqual(callsBeforeRelease, 1)
        await gate.release()
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        let maxCount = await probe.maxCurrentCount
        XCTAssertEqual(maxCount, 1)
    }

    func testDiscardAllClearsQueueAndPartialFilesOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("discard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["running", "done", "waiting"].map { root.appendingPathComponent($0) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for file in files {
            try Data([1]).write(to: file)
        }
        let store = JSONTransferQueueStore(fileURL: root.appendingPathComponent("state/queue.json"))
        let probe = TransferProbe()
        let gate = AsyncTestGate()
        let partial = files[0]
        let engine = TransferEngine(
            executor: makeProbeExecutor(probe: probe, gate: gate) { _, _ in
                // 멈춘 뒤에도 마지막 조각을 쓰는 실행기를 흉내 냅니다.
                try Data(repeating: 1, count: 10).write(to: partial)
            },
            store: store,
            sleeper: instantSleeper
        )
        var items = [
            makeTransferItem(id: "running", direction: .download),
            makeTransferItem(id: "done", direction: .download, state: .done),
            makeTransferItem(id: "waiting", direction: .download, state: .paused),
        ]
        for index in items.indices {
            items[index].destinationReference = files[index].path
        }
        await engine.setPerfLevel(.fast)
        await engine.enqueue(batch: makeTransferBatch(items: items, direction: .download))
        _ = await waitUntil { await probe.callCount(id: "running") == 1 }

        let discard = Task { try await engine.discardAll() }
        let isEmptied = await waitUntil { await (try? store.load())?.batches.isEmpty == true }
        XCTAssertTrue(isEmptied, "보내던 조각을 기다리기 전에 빈 대기열을 저장합니다")
        await gate.release()
        try await discard.value

        // 시작하지 않은 항목의 자리에 있는 파일은 사용자 것입니다.
        XCTAssertEqual(files.map { FileManager.default.fileExists(atPath: $0.path) }, [false, true, true])
        await engine.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "late")]))
        let stored = try await store.load()
        XCTAssertEqual(stored, TransferQueueSnapshot(perfLevel: .fast))
        let lateCalls = await probe.callCount(id: "late")
        XCTAssertEqual(lateCalls, 0)
    }
}
