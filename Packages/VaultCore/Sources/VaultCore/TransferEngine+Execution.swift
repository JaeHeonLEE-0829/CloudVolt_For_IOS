import DriveClient
import Foundation

/// `TransferEngine`의 실행·재시도 내부 로직입니다.
extension TransferEngine {
    // MARK: - 실행·재시도

    func execute(itemID: String, generation: UUID) async {
        while true {
            guard isCurrent(itemID: itemID, generation: generation), let item = beginAttempt(itemID: itemID) else {
                finishExecution(itemID: itemID, generation: generation)
                return
            }
            do {
                let pace = TransferPace(
                    rateGate: rateLimitGate(for: item.direction),
                    chunkByteCount: perfLevel.chunkByteCount
                )
                try await executor.transfer(item: item, pace: pace) { [self] bytes in
                    await recordProgress(itemID: itemID, generation: generation, bytes: bytes)
                }
                if isCurrent(itemID: itemID, generation: generation) {
                    completeItem(itemID: itemID)
                }
                finishExecution(itemID: itemID, generation: generation)
                return
            } catch {
                let shouldRetry = await handleFailure(itemID: itemID, generation: generation, error: error)
                if !shouldRetry {
                    finishExecution(itemID: itemID, generation: generation)
                    return
                }
            }
        }
    }

    func isCurrent(itemID: String, generation: UUID) -> Bool {
        runningGenerations[itemID] == generation && findItem(itemID)?.state == .running
    }

    func beginAttempt(itemID: String) -> TransferItem? {
        var started: TransferItem?
        updateItem(itemID) { item in
            item.attemptCount += 1
            item.errorMessage = nil
            item.updatedAt = clock.now()
            started = item
        }
        if let started {
            batchConditions[started.batchID] = nil
            refreshBatchStates()
            persistSoon()
        }
        return started
    }

    func completeItem(itemID: String) {
        updateItem(itemID) { item in
            item.state = .done
            if item.totalBytes > 0 {
                item.transferredBytes = item.totalBytes
            }
            item.errorMessage = nil
            item.completedAt = clock.now()
            item.updatedAt = clock.now()
        }
    }

    /// 실패를 분류합니다. 재시도 대기를 마치고 다시 시도해야 하면 `true`입니다.
    func handleFailure(itemID: String, generation: UUID, error: Error) async -> Bool {
        guard isCurrent(itemID: itemID, generation: generation), !Task.isCancelled else {
            return false
        }
        let failure = classify(error)
        guard let item = findItem(itemID) else {
            return false
        }
        switch failure {
        case .offline:
            return await waitForRetry(
                item: item,
                generation: generation,
                condition: .offline,
                message: failure.koreanMessage,
                retryAfter: nil
            )
        case let .quota(retryAfterSeconds):
            return await waitForRetry(
                item: item,
                generation: generation,
                condition: .waitingQuota,
                message: failure.koreanMessage,
                retryAfter: retryAfterSeconds
            )
        case let .retryable(message):
            guard item.attemptCount < backoff.maxAttempts else {
                failItem(itemID: itemID, message: message)
                return false
            }
            return await waitForRetry(
                item: item,
                generation: generation,
                condition: nil,
                message: message,
                retryAfter: nil
            )
        case let .fatal(message):
            failItem(itemID: itemID, message: message)
            return false
        }
    }

    func waitForRetry(
        item: TransferItem,
        generation: UUID,
        condition: TransferBatchState?,
        message: String,
        retryAfter: TimeInterval?
    ) async -> Bool {
        if let condition {
            batchConditions[item.batchID] = condition
        }
        updateItem(item.id) { $0.errorMessage = message }
        refreshBatchStates()
        await persist()
        let delay = backoff.delay(
            attempt: item.attemptCount,
            retryAfter: retryAfter,
            jitterUnit: Double.random(in: 0 ... 1)
        )
        await sleeper(delay)
        guard isCurrent(itemID: item.id, generation: generation), !Task.isCancelled else {
            return false
        }
        batchConditions[item.batchID] = nil
        refreshBatchStates()
        return true
    }

    func classify(_ error: Error) -> TransferFailure {
        if let failure = error as? TransferFailure {
            return failure
        }
        if let driveError = error as? DriveError {
            return TransferFailure(driveError: driveError)
        }
        // 멈추거나 취소한 전송은 여기까지 오지 않습니다. 시스템이 끊은 요청이므로 다시 시도합니다.
        if error is CancellationError {
            return TransferFailure(driveError: .connectionInterrupted)
        }
        // 알 수 없는 오류의 원문은 경로 등 민감정보가 섞일 수 있어 노출하지 않습니다.
        return .fatal(message: "전송 중 문제가 발생했습니다. 다시 시도해 주세요.")
    }

    func failItem(itemID: String, message: String) {
        updateItem(itemID) { item in
            item.state = .failed
            item.errorMessage = message
            item.completedAt = clock.now()
            item.updatedAt = clock.now()
        }
    }

    func finishExecution(itemID: String, generation: UUID) {
        if runningGenerations[itemID] == generation {
            runningTasks[itemID] = nil
            runningGenerations[itemID] = nil
        }
        refreshBatchStates()
        persistSoon()
        schedule()
    }

    func recordProgress(itemID: String, generation: UUID, bytes: Int64) {
        guard isCurrent(itemID: itemID, generation: generation) else {
            return
        }
        updateItem(itemID) { item in
            // 이어받아 나아간 다운로드는 시도 횟수를 새로 셉니다. 큰 파일이 드문드문 끊겨도 실패하지 않습니다.
            if item.direction == .download, bytes > item.transferredBytes {
                item.attemptCount = 1
            }
            item.transferredBytes = item.totalBytes > 0
                ? min(max(0, bytes), item.totalBytes)
                : max(0, bytes)
            item.updatedAt = clock.now()
        }
        let totalTransferred = batches.flatMap(\.items).reduce(Int64(0)) { $0 + $1.transferredBytes }
        etaEstimator.record(transferredBytes: totalTransferred, at: clock.now())
        // 진행률 저장은 1초에 한 번으로 제한합니다.
        if let lastProgressPersist, clock.now().timeIntervalSince(lastProgressPersist) < 1 {
            return
        }
        lastProgressPersist = clock.now()
        persistSoon()
    }
}
