import Foundation
import VaultCore
import XCTest

// MARK: - 테스트 도우미

typealias TransferProgressHandler = @Sendable (Int64) async -> Void

struct ClosureTransferExecutor: TransferExecuting {
    let body: @Sendable (TransferItem, TransferProgressHandler) async throws -> Void

    func transfer(item: TransferItem, progress: @escaping @Sendable (Int64) async -> Void) async throws {
        try await body(item, progress)
    }
}

actor TransferProbe {
    private(set) var startedIDs: [String] = []
    private(set) var currentCount = 0
    private(set) var maxCurrentCount = 0
    private var callsByID: [String: Int] = [:]

    func begin(id: String) -> Int {
        startedIDs.append(id)
        currentCount += 1
        maxCurrentCount = max(maxCurrentCount, currentCount)
        callsByID[id, default: 0] += 1
        return callsByID[id] ?? 1
    }

    func end() {
        currentCount -= 1
    }

    func callCount(id: String) -> Int {
        callsByID[id] ?? 0
    }
}

actor AsyncTestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen {
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isOpen = true
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }
}

actor SleepRecorder {
    private(set) var delays: [TimeInterval] = []

    func record(_ delay: TimeInterval) {
        delays.append(delay)
    }
}

/// 게이트가 닫혀 있으면 핸들러 실행 전에 멈추는 실행기를 만듭니다.
func makeProbeExecutor(
    probe: TransferProbe,
    gate: AsyncTestGate? = nil,
    handler: @escaping @Sendable (TransferItem, Int) async throws -> Void = { _, _ in }
) -> ClosureTransferExecutor {
    ClosureTransferExecutor { item, _ in
        let call = await probe.begin(id: item.id)
        do {
            if let gate {
                await gate.wait()
            }
            try await handler(item, call)
        } catch {
            await probe.end()
            throw error
        }
        await probe.end()
    }
}

func makeTransferItem(
    id: String,
    batchID: String = "batch",
    direction: TransferDirection = .upload,
    state: TransferItemState = .waiting,
    totalBytes: Int64 = 100
) -> TransferItem {
    TransferItem(
        id: id,
        batchID: batchID,
        direction: direction,
        name: "\(id).txt",
        totalBytes: totalBytes,
        state: state
    )
}

func makeTransferBatch(
    id: String = "batch",
    items: [TransferItem],
    direction: TransferDirection = .upload
) -> TransferBatch {
    TransferBatch(id: id, direction: direction, title: "테스트 전송", items: items)
}

func waitUntil(
    timeoutSeconds: Double = 5,
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if await condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return await condition()
}

let instantSleeper: @Sendable (TimeInterval) async -> Void = { _ in }

// MARK: - 상태 전이

final class TransferEngineStateTests: XCTestCase {
    func testEnqueueRunsToDoneWithProgressAndStatistics() async {
        let executor = ClosureTransferExecutor { item, progress in
            await progress(item.totalBytes / 2)
            await progress(item.totalBytes)
        }
        let engine = TransferEngine(executor: executor, sleeper: instantSleeper)
        let item = makeTransferItem(id: "a")
        await engine.enqueue(batch: makeTransferBatch(items: [item]))

        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        let snapshot = await engine.snapshot()
        XCTAssertEqual(snapshot.batches.first?.items.first?.state, .done)
        XCTAssertEqual(snapshot.batches.first?.items.first?.transferredBytes, 100)
        XCTAssertEqual(snapshot.batches.first?.progress, 1)
        let statistics = await engine.statistics()
        XCTAssertEqual(statistics.completedCount, 1)
        XCTAssertEqual(statistics.uploadedBytes, 100)
        let history = await engine.history()
        XCTAssertEqual(history.map(\.id), ["a"])
    }

    func testScanningAskingThenResolveConflict() async {
        let probe = TransferProbe()
        let engine = TransferEngine(executor: makeProbeExecutor(probe: probe), sleeper: instantSleeper)
        let batchID = await engine.beginScanning(direction: .upload, title: "스캔")
        var snapshot = await engine.snapshot()
        XCTAssertEqual(snapshot.batches.first?.state, .scanning)

        let first = makeTransferItem(id: "a", batchID: batchID, state: .asking)
        let second = makeTransferItem(id: "b", batchID: batchID, state: .asking)
        await engine.finishScanning(batchID: batchID, items: [first, second])
        snapshot = await engine.snapshot()
        XCTAssertEqual(snapshot.batches.first?.state, .asking)
        let startedBeforeResolve = await probe.startedIDs
        XCTAssertTrue(startedBeforeResolve.isEmpty)

        await engine.resolveConflict(itemID: "a", policy: .replace)
        snapshot = await engine.snapshot()
        // 다른 확인 항목이 남아 있어 배치는 아직 시작하지 않습니다.
        XCTAssertEqual(snapshot.batches.first?.state, .asking)
        XCTAssertEqual(snapshot.batches.first?.items.first?.state, .waiting)
        XCTAssertEqual(snapshot.batches.first?.items.first?.resolvedConflictPolicy, .replace)

        await engine.resolveConflict(itemID: "b", policy: .skip)
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        snapshot = await engine.snapshot()
        XCTAssertEqual(snapshot.batches.first?.items.map(\.state), [.done, .skipped])
        XCTAssertEqual(snapshot.batches.first?.completedCount, 1)
    }

    func testPauseAndResumeItem() async {
        let probe = TransferProbe()
        let gate = AsyncTestGate()
        let engine = TransferEngine(
            executor: makeProbeExecutor(probe: probe, gate: gate),
            sleeper: instantSleeper
        )
        await engine.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "a")]))
        let started = await waitUntil { await probe.startedIDs.count == 1 }
        XCTAssertTrue(started)

        await engine.pause(itemID: "a")
        var snapshot = await engine.snapshot()
        XCTAssertEqual(snapshot.batches.first?.items.first?.state, .paused)
        await gate.release()
        try? await Task.sleep(nanoseconds: 100_000_000)
        snapshot = await engine.snapshot()
        XCTAssertEqual(snapshot.batches.first?.items.first?.state, .paused)
        let callsWhilePaused = await probe.callCount(id: "a")
        XCTAssertEqual(callsWhilePaused, 1)

        await engine.resume(itemID: "a")
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        let totalCalls = await probe.callCount(id: "a")
        XCTAssertEqual(totalCalls, 2)
    }

    func testCancelItemKeepsCancelledState() async {
        let probe = TransferProbe()
        let gate = AsyncTestGate()
        let engine = TransferEngine(
            executor: makeProbeExecutor(probe: probe, gate: gate),
            sleeper: instantSleeper
        )
        await engine.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "a")]))
        let started = await waitUntil { await probe.startedIDs.count == 1 }
        XCTAssertTrue(started)

        await engine.cancel(itemID: "a")
        await gate.release()
        try? await Task.sleep(nanoseconds: 100_000_000)
        let snapshot = await engine.snapshot()
        XCTAssertEqual(snapshot.batches.first?.items.first?.state, .cancelled)
        XCTAssertEqual(snapshot.batches.first?.state, .cancelled)
        let calls = await probe.callCount(id: "a")
        XCTAssertEqual(calls, 1)
    }

    func testCancelledDownloadRemovesPartialFileAndEmptyFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("사진", isDirectory: true)
        let partial = folder.appendingPathComponent("a.jpg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let probe = TransferProbe()
        let gate = AsyncTestGate()
        let engine = TransferEngine(
            executor: makeProbeExecutor(probe: probe, gate: gate) { _, _ in
                // 취소 뒤에도 마지막 조각을 쓰는 실행기를 흉내 냅니다.
                try Data(repeating: 1, count: 10).write(to: partial)
            },
            sleeper: instantSleeper
        )
        var item = makeTransferItem(id: "a", direction: .download)
        item.relativePath = "사진/a.jpg"
        item.destinationReference = partial.path
        await engine.enqueue(batch: makeTransferBatch(items: [item], direction: .download))
        let started = await waitUntil { await probe.startedIDs.count == 1 }
        XCTAssertTrue(started)

        await engine.cancel(itemID: "a")
        await gate.release()
        let removed = await waitUntil { !FileManager.default.fileExists(atPath: folder.path) }
        XCTAssertTrue(removed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
    }

    func testPausedDownloadKeepsPartialFile() async throws {
        let partial = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: partial) }
        try Data(repeating: 1, count: 10).write(to: partial)
        let probe = TransferProbe()
        let gate = AsyncTestGate()
        let engine = TransferEngine(executor: makeProbeExecutor(probe: probe, gate: gate), sleeper: instantSleeper)
        var item = makeTransferItem(id: "a", direction: .download)
        item.destinationReference = partial.path
        await engine.enqueue(batch: makeTransferBatch(items: [item], direction: .download))
        _ = await waitUntil { await probe.startedIDs.count == 1 }

        await engine.pause(itemID: "a")
        await gate.release()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
    }

    func testPauseAllAndResumeAll() async {
        let probe = TransferProbe()
        let gate = AsyncTestGate()
        let engine = TransferEngine(
            executor: makeProbeExecutor(probe: probe, gate: gate),
            sleeper: instantSleeper
        )
        let items = ["a", "b", "c"].map { makeTransferItem(id: $0) }
        await engine.enqueue(batch: makeTransferBatch(items: items))
        let started = await waitUntil { await probe.startedIDs.count == 2 }
        XCTAssertTrue(started)

        await engine.pauseAll()
        var snapshot = await engine.snapshot()
        XCTAssertTrue(snapshot.isPaused)
        XCTAssertEqual(snapshot.batches.first?.items.map(\.state), [.paused, .paused, .waiting])
        await gate.release()
        try? await Task.sleep(nanoseconds: 100_000_000)
        let startedWhilePaused = await probe.startedIDs
        XCTAssertEqual(startedWhilePaused.count, 2)

        await engine.resumeAll()
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        snapshot = await engine.snapshot()
        XCTAssertFalse(snapshot.isPaused)
        XCTAssertEqual(snapshot.batches.first?.items.map(\.state), [.done, .done, .done])
    }

    func testMoveToFrontJumpsQueue() async {
        let probe = TransferProbe()
        let gate = AsyncTestGate()
        let engine = TransferEngine(
            executor: makeProbeExecutor(probe: probe, gate: gate),
            sleeper: instantSleeper
        )
        await engine.pauseAll()
        let items = ["a", "b", "c"].map { makeTransferItem(id: $0) }
        await engine.enqueue(batch: makeTransferBatch(items: items))
        await engine.moveToFront(itemID: "c")
        await engine.resumeAll()

        let started = await waitUntil { await probe.startedIDs.count == 2 }
        XCTAssertTrue(started)
        let startedIDs = await probe.startedIDs
        XCTAssertEqual(Set(startedIDs), ["a", "c"])
        await gate.release()
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
    }

    func testConcurrencyLimitFollowsPerfLevel() async {
        let probe = TransferProbe()
        let gate = AsyncTestGate()
        let engine = TransferEngine(
            executor: makeProbeExecutor(probe: probe, gate: gate),
            sleeper: instantSleeper
        )
        await engine.setPerfLevel(.fast)
        let items = (0 ..< 10).map { makeTransferItem(id: "item-\($0)") }
        await engine.enqueue(batch: makeTransferBatch(items: items))

        let started = await waitUntil { await probe.startedIDs.count == 4 }
        XCTAssertTrue(started)
        try? await Task.sleep(nanoseconds: 100_000_000)
        let startedCount = await probe.startedIDs.count
        let maxCurrent = await probe.maxCurrentCount
        XCTAssertEqual(startedCount, 4)
        XCTAssertEqual(maxCurrent, 4)

        await gate.release()
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        let finalMax = await probe.maxCurrentCount
        XCTAssertLessThanOrEqual(finalMax, 4)
    }

    func testClearCompletedRemovesFinishedItemsAndEmptyBatches() async {
        let probe = TransferProbe()
        let executor = makeProbeExecutor(probe: probe) { item, _ in
            if item.id == "bad" {
                throw TransferFailure.fatal(message: "실패")
            }
        }
        let engine = TransferEngine(executor: executor, sleeper: instantSleeper)
        await engine.enqueue(batch: makeTransferBatch(id: "one", items: [
            makeTransferItem(id: "good", batchID: "one"),
            makeTransferItem(id: "bad", batchID: "one"),
        ]))
        await engine.enqueue(batch: makeTransferBatch(id: "two", items: [
            makeTransferItem(id: "only", batchID: "two"),
        ]))
        let settled = await waitUntil {
            let states = await engine.snapshot().batches.map(\.state)
            return states == [.failed, .done]
        }
        XCTAssertTrue(settled)

        await engine.clearCompleted()
        let snapshot = await engine.snapshot()
        XCTAssertEqual(snapshot.batches.map(\.id), ["one"])
        XCTAssertEqual(snapshot.batches.first?.items.map(\.id), ["bad"])
    }
}

// MARK: - 실패·재시도

final class TransferEngineFailureTests: XCTestCase {
    func testQuotaWaitsRetryAfterThenResumes() async {
        let probe = TransferProbe()
        let recorder = SleepRecorder()
        let executor = makeProbeExecutor(probe: probe) { _, call in
            if call == 1 {
                throw TransferFailure.quota(retryAfterSeconds: 30)
            }
        }
        let engine = TransferEngine(executor: executor) { delay in
            await recorder.record(delay)
        }
        await engine.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "a")]))

        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        let delays = await recorder.delays
        XCTAssertEqual(delays.count, 1)
        XCTAssertGreaterThanOrEqual(delays.first ?? 0, 30)
        let calls = await probe.callCount(id: "a")
        XCTAssertEqual(calls, 2)
    }

    func testQuotaShowsWaitingQuotaStateWhileWaiting() async {
        let probe = TransferProbe()
        let sleepGate = AsyncTestGate()
        let executor = makeProbeExecutor(probe: probe) { _, call in
            if call == 1 {
                throw TransferFailure.quota(retryAfterSeconds: 5)
            }
        }
        let engine = TransferEngine(executor: executor) { _ in
            await sleepGate.wait()
        }
        await engine.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "a")]))

        let waiting = await waitUntil { await engine.snapshot().batches.first?.state == .waitingQuota }
        XCTAssertTrue(waiting)
        await sleepGate.release()
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
    }

    func testOfflineShowsOfflineStateAndRetries() async {
        let probe = TransferProbe()
        let sleepGate = AsyncTestGate()
        let executor = makeProbeExecutor(probe: probe) { _, call in
            if call <= 2 {
                throw TransferFailure.offline
            }
        }
        let engine = TransferEngine(executor: executor) { _ in
            await sleepGate.wait()
        }
        await engine.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "a")]))

        let offline = await waitUntil { await engine.snapshot().batches.first?.state == .offline }
        XCTAssertTrue(offline)
        await sleepGate.release()
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        let calls = await probe.callCount(id: "a")
        XCTAssertEqual(calls, 3)
    }

    func testFatalFailureThenRetryFailed() async {
        let probe = TransferProbe()
        let executor = makeProbeExecutor(probe: probe) { _, call in
            if call == 1 {
                throw TransferFailure.fatal(message: "권한이 없습니다.")
            }
        }
        let engine = TransferEngine(executor: executor, sleeper: instantSleeper)
        await engine.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "a")]))

        let failed = await waitUntil { await engine.snapshot().batches.first?.state == .failed }
        XCTAssertTrue(failed)
        var snapshot = await engine.snapshot()
        XCTAssertEqual(snapshot.batches.first?.items.first?.errorMessage, "권한이 없습니다.")
        XCTAssertEqual(snapshot.batches.first?.failedCount, 1)

        await engine.retryFailed()
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        snapshot = await engine.snapshot()
        XCTAssertNil(snapshot.batches.first?.items.first?.errorMessage)
        let calls = await probe.callCount(id: "a")
        XCTAssertEqual(calls, 2)
    }

    func testRetryableFailureStopsAtMaxAttempts() async {
        let probe = TransferProbe()
        let executor = makeProbeExecutor(probe: probe) { _, _ in
            throw TransferFailure.retryable(message: "서버 오류")
        }
        let backoff = TransferBackoffPolicy(baseDelay: 0.01, maxDelay: 0.1, maxAttempts: 3)
        let engine = TransferEngine(executor: executor, backoff: backoff, sleeper: instantSleeper)
        await engine.enqueue(batch: makeTransferBatch(items: [makeTransferItem(id: "a")]))

        let failed = await waitUntil { await engine.snapshot().batches.first?.state == .failed }
        XCTAssertTrue(failed)
        let calls = await probe.callCount(id: "a")
        XCTAssertEqual(calls, 3)
        let snapshot = await engine.snapshot()
        XCTAssertEqual(snapshot.batches.first?.items.first?.attemptCount, 3)
    }
}

// MARK: - 영속·복원

final class TransferEnginePersistenceTests: XCTestCase {
    private func temporaryStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("transfer-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("queue.json")
    }

    func testRestoreTurnsRunningIntoWaitingAndKeepsAskingPaused() async throws {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent()) }
        let store = JSONTransferQueueStore(fileURL: storeURL)
        let probe = TransferProbe()
        let first = TransferEngine(executor: makeProbeExecutor(probe: probe), store: store, sleeper: instantSleeper)
        await first.pauseAll()
        await first.setPerfLevel(.fast)
        await first.setRateLimits(uploadBytesPerSecond: 1_024, downloadBytesPerSecond: nil)
        await first.enqueue(batch: makeTransferBatch(items: [
            makeTransferItem(id: "running", state: .running),
            makeTransferItem(id: "asking", state: .asking),
            makeTransferItem(id: "paused", state: .paused),
            makeTransferItem(id: "waiting", state: .waiting),
        ]))

        let second = TransferEngine(executor: makeProbeExecutor(probe: probe), store: store, sleeper: instantSleeper)
        try await second.restore()
        let snapshot = await second.snapshot()
        XCTAssertTrue(snapshot.isPaused)
        XCTAssertEqual(snapshot.perfLevel, .fast)
        XCTAssertEqual(snapshot.uploadLimitBytesPerSecond, 1_024)
        XCTAssertNil(snapshot.downloadLimitBytesPerSecond)
        XCTAssertEqual(
            snapshot.batches.first?.items.map(\.state),
            [.waiting, .asking, .paused, .waiting]
        )
        let started = await probe.startedIDs
        XCTAssertTrue(started.isEmpty)
    }

    func testRestoreResumesWaitingItems() async throws {
        let storeURL = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent()) }
        let store = JSONTransferQueueStore(fileURL: storeURL)
        let snapshot = TransferQueueSnapshot(batches: [
            makeTransferBatch(items: [makeTransferItem(id: "a", state: .running)]),
        ])
        try await store.save(snapshot)

        let probe = TransferProbe()
        let engine = TransferEngine(executor: makeProbeExecutor(probe: probe), store: store, sleeper: instantSleeper)
        try await engine.restore()
        let finished = await waitUntil { await engine.snapshot().batches.first?.state == .done }
        XCTAssertTrue(finished)
        let calls = await probe.callCount(id: "a")
        XCTAssertEqual(calls, 1)
    }
}
