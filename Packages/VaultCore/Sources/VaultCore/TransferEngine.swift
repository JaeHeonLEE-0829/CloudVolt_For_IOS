import DriveClient
import Foundation

/// 전송 큐 상태 머신입니다.
///
/// 동시 실행 수는 성능 단계가 정하고, 우선순위가 높은 항목부터 등록 순으로 실행합니다.
/// 오프라인·할당량·일시 오류는 백오프 후 자동 재시도하고, 일시정지/취소는
/// 실행 중 Task 취소로 전파하되 항목 상태는 `paused`/`cancelled`로 유지합니다.
/// 상태가 바뀔 때마다 스냅샷을 저장소에 기록합니다(저장 실패는 무시).
public actor TransferEngine {
    let executor: any TransferExecuting
    let store: (any TransferQueueStoring)?
    let clock: any BrowserClock
    let backoff: TransferBackoffPolicy
    let sleeper: @Sendable (TimeInterval) async -> Void

    var batches: [TransferBatch] = []
    var perfLevel: TransferPerfLevel = .normal
    var uploadLimitBytesPerSecond: Int64?
    var downloadLimitBytesPerSecond: Int64?
    var isPaused = false

    /// 등록 순서입니다. 작을수록 먼저 실행됩니다.
    var itemOrder: [String: Int] = [:]
    var nextOrder = 0
    var frontOrder = 0
    var runningTasks: [String: Task<Void, Never>] = [:]
    var runningGenerations: [String: UUID] = [:]
    /// 멈추라고 했지만 보내던 조각이 남아 아직 끝나지 않았을 수 있는 작업입니다.
    var stoppingTasks: [String: Task<Void, Never>] = [:]
    /// 로그아웃해 버린 엔진입니다. 더 전송하거나 저장하지 않습니다.
    var isDiscarded = false
    /// 전체 일시정지로 멈춘 항목입니다. `resumeAll` 때 이 항목만 되살립니다.
    var autoPausedItemIDs: Set<String> = []
    var pausedBatchIDs: Set<String> = []
    /// 재시도 대기 중인 배치의 일시 상태(오프라인/할당량)입니다.
    var batchConditions: [String: TransferBatchState] = [:]
    var etaEstimator = TransferETAEstimator()
    var saveChain: Task<Void, Never>?
    /// 마지막으로 예약한 저장과 끝난 저장의 번호입니다.
    var saveRevision = 0
    var savedRevision = 0
    var lastProgressPersist: Date?

    let uploadGate: TransferRateLimitGate
    let downloadGate: TransferRateLimitGate

    public init(
        executor: any TransferExecuting,
        store: (any TransferQueueStoring)? = nil,
        clock: any BrowserClock = SystemBrowserClock(),
        backoff: TransferBackoffPolicy = .default,
        sleeper: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        self.executor = executor
        self.store = store
        self.clock = clock
        self.backoff = backoff
        self.sleeper = sleeper
        uploadGate = TransferRateLimitGate(clock: clock, sleeper: sleeper)
        downloadGate = TransferRateLimitGate(clock: clock, sleeper: sleeper)
    }

    func registerItems(in batch: inout TransferBatch) {
        for index in batch.items.indices {
            batch.items[index].batchID = batch.id
            if itemOrder[batch.items[index].id] == nil {
                itemOrder[batch.items[index].id] = nextOrder
                nextOrder += 1
            }
        }
    }

    // MARK: - 스케줄링

    func schedule() {
        guard !isPaused, !isDiscarded else {
            return
        }
        while runningTasks.count < perfLevel.maxConcurrentTransfers {
            guard let item = nextCandidate() else {
                return
            }
            start(itemID: item.id)
        }
    }

    private func nextCandidate() -> TransferItem? {
        var candidates: [TransferItem] = []
        for batch in batches {
            guard !pausedBatchIDs.contains(batch.id) else {
                continue
            }
            // 확인이 필요한 항목이 있는 배치는 해결될 때까지 시작하지 않습니다.
            guard !batch.items.contains(where: { $0.state == .asking }) else {
                continue
            }
            candidates += batch.items.filter { $0.state == .waiting }
        }
        return candidates.sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            return (itemOrder[lhs.id] ?? Int.max) < (itemOrder[rhs.id] ?? Int.max)
        }.first
    }

    private func start(itemID: String) {
        guard updateItem(itemID, { item in
            item.state = .running
            item.updatedAt = clock.now()
        }) else {
            return
        }
        autoPausedItemIDs.remove(itemID)
        let generation = UUID()
        runningGenerations[itemID] = generation
        // 바로 다시 시작하면 앞 작업과 같은 파일이나 업로드 세션에 함께 쓰지 않게 기다립니다.
        let stopping = stoppingTasks.removeValue(forKey: itemID)
        runningTasks[itemID] = Task { [self] in
            await stopping?.value
            await execute(itemID: itemID, generation: generation)
        }
        refreshBatchStates()
        persistSoon()
    }

    /// 실행 중 Task를 취소하고 슬롯을 비웁니다. 항목 상태는 호출자가 정합니다.
    func cancelRunningTask(itemID: String) {
        if let task = runningTasks.removeValue(forKey: itemID) {
            task.cancel()
            stoppingTasks[itemID] = task
        }
        runningGenerations[itemID] = nil
    }

    // MARK: - 항목·배치 상태

    func findItem(_ itemID: String) -> TransferItem? {
        for batch in batches {
            if let item = batch.items.first(where: { $0.id == itemID }) {
                return item
            }
        }
        return nil
    }

    @discardableResult
    func updateItem(_ itemID: String, _ mutate: (inout TransferItem) -> Void) -> Bool {
        for batchIndex in batches.indices {
            if let itemIndex = batches[batchIndex].items.firstIndex(where: { $0.id == itemID }) {
                mutate(&batches[batchIndex].items[itemIndex])
                return true
            }
        }
        return false
    }

    /// 배치 상태를 항목 상태들에서 파생해 일관되게 유지합니다.
    func refreshBatchStates() {
        for index in batches.indices {
            batches[index].state = derivedState(of: batches[index])
        }
    }

    private func derivedState(of batch: TransferBatch) -> TransferBatchState {
        let items = batch.items
        guard !items.isEmpty else {
            return batch.state
        }
        if items.allSatisfy(\.state.isTerminal) {
            if items.contains(where: { $0.state == .failed }) {
                return .failed
            }
            if items.allSatisfy({ $0.state == .cancelled }) {
                return .cancelled
            }
            return .done
        }
        if pausedBatchIDs.contains(batch.id) {
            return .paused
        }
        if let condition = batchConditions[batch.id] {
            return condition
        }
        if items.contains(where: { $0.state == .asking }) {
            return .asking
        }
        if isPaused {
            return .paused
        }
        if items.contains(where: { $0.state == .running }) {
            return .running
        }
        if items.contains(where: { $0.state == .waiting }) {
            return .waiting
        }
        return .paused
    }
}
