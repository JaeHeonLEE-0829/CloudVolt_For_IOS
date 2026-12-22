import Foundation

/// `TransferEngine`의 제어·조회 연산입니다.
public extension TransferEngine {
    // MARK: - 전체 제어

    /// 모든 전송을 일시정지합니다. 실행 중 항목은 Task 취소로 멈춥니다.
    func pauseAll() async {
        isPaused = true
        for itemID in Array(runningTasks.keys) {
            cancelRunningTask(itemID: itemID)
            autoPausedItemIDs.insert(itemID)
            updateItem(itemID) { item in
                if item.state == .running {
                    item.state = .paused
                    item.updatedAt = clock.now()
                }
            }
        }
        batchConditions = [:]
        refreshBatchStates()
        await persist()
    }

    /// 전체 일시정지를 풉니다. 전체 일시정지로 멈춘 항목만 되살립니다.
    func resumeAll() async {
        isPaused = false
        for itemID in autoPausedItemIDs {
            updateItem(itemID) { item in
                if item.state == .paused {
                    item.state = .waiting
                    item.updatedAt = clock.now()
                }
            }
        }
        autoPausedItemIDs = []
        refreshBatchStates()
        await persist()
        schedule()
    }

    // MARK: - 배치 제어

    func pause(batchID: String) async {
        pausedBatchIDs.insert(batchID)
        for item in items(inBatch: batchID) where item.state == .running {
            cancelRunningTask(itemID: item.id)
            autoPausedItemIDs.insert(item.id)
            updateItem(item.id) { $0.state = .paused }
        }
        clearConditionIfIdle(batchID: batchID)
        refreshBatchStates()
        await persist()
        schedule()
    }

    func resume(batchID: String) async {
        pausedBatchIDs.remove(batchID)
        for item in items(inBatch: batchID) where item.state == .paused {
            autoPausedItemIDs.remove(item.id)
            updateItem(item.id) { $0.state = .waiting }
        }
        refreshBatchStates()
        await persist()
        schedule()
    }

    func cancel(batchID: String) async {
        pausedBatchIDs.remove(batchID)
        batchConditions[batchID] = nil
        for item in items(inBatch: batchID) where !item.state.isTerminal {
            cancelDiscardingPartial(item)
            autoPausedItemIDs.remove(item.id)
            updateItem(item.id) { entry in
                entry.state = .cancelled
                entry.completedAt = clock.now()
                entry.updatedAt = clock.now()
            }
        }
        refreshBatchStates()
        await persist()
        schedule()
    }

    // MARK: - 항목 제어

    func pause(itemID: String) async {
        guard let item = findItem(itemID), item.state == .running || item.state == .waiting else {
            return
        }
        cancelRunningTask(itemID: itemID)
        updateItem(itemID) { entry in
            entry.state = .paused
            entry.updatedAt = clock.now()
        }
        clearConditionIfIdle(batchID: item.batchID)
        refreshBatchStates()
        await persist()
        schedule()
    }

    func resume(itemID: String) async {
        releaseFromPausedBatch(itemID: itemID)
        autoPausedItemIDs.remove(itemID)
        updateItem(itemID) { item in
            if item.state == .paused {
                item.state = .waiting
                item.updatedAt = clock.now()
            }
        }
        refreshBatchStates()
        await persist()
        schedule()
    }

    func cancel(itemID: String) async {
        guard let item = findItem(itemID), !item.state.isTerminal else {
            return
        }
        cancelDiscardingPartial(item)
        autoPausedItemIDs.remove(itemID)
        updateItem(itemID) { entry in
            entry.state = .cancelled
            entry.completedAt = clock.now()
            entry.updatedAt = clock.now()
        }
        clearConditionIfIdle(batchID: item.batchID)
        refreshBatchStates()
        await persist()
        schedule()
    }

    /// 실패/취소된 항목을 다시 대기열에 넣습니다.
    func retry(itemID: String) async {
        releaseFromPausedBatch(itemID: itemID)
        updateItem(itemID) { item in
            if item.state == .failed || item.state == .cancelled {
                item.state = .waiting
                item.attemptCount = 0
                item.errorMessage = nil
                item.completedAt = nil
                item.updatedAt = clock.now()
            }
        }
        refreshBatchStates()
        await persist()
        schedule()
    }

    /// 실패한 모든 항목을 다시 대기열에 넣습니다.
    func retryFailed() async {
        for batchIndex in batches.indices {
            for itemIndex in batches[batchIndex].items.indices {
                guard batches[batchIndex].items[itemIndex].state == .failed else {
                    continue
                }
                batches[batchIndex].items[itemIndex].state = .waiting
                batches[batchIndex].items[itemIndex].attemptCount = 0
                batches[batchIndex].items[itemIndex].errorMessage = nil
                batches[batchIndex].items[itemIndex].completedAt = nil
                batches[batchIndex].items[itemIndex].updatedAt = clock.now()
            }
        }
        refreshBatchStates()
        await persist()
        schedule()
    }

    /// 항목을 우선순위 최상으로 올리고 큐 맨 앞으로 보냅니다.
    func moveToFront(itemID: String) async {
        frontOrder -= 1
        itemOrder[itemID] = frontOrder
        updateItem(itemID) { $0.priority = .high }
        refreshBatchStates()
        await persist()
        schedule()
    }

    /// 완료/건너뜀/취소 항목과 빈 배치를 제거합니다. 스캔 중인 배치는 유지합니다.
    func clearCompleted() async {
        for batchIndex in batches.indices {
            batches[batchIndex].items.removeAll { item in
                item.state == .done || item.state == .skipped || item.state == .cancelled
            }
        }
        let removedIDs = Set(batches.filter { $0.items.isEmpty && $0.state != .scanning }.map(\.id))
        batches.removeAll { removedIDs.contains($0.id) }
        for batchID in removedIDs {
            pausedBatchIDs.remove(batchID)
            batchConditions[batchID] = nil
        }
        let remainingIDs = Set(batches.flatMap(\.items).map(\.id))
        itemOrder = itemOrder.filter { remainingIDs.contains($0.key) }
        autoPausedItemIDs.formIntersection(remainingIDs)
        refreshBatchStates()
        await persist()
    }

    /// 확인이 필요한 항목의 처리 방법을 정합니다. `skip`이면 건너뜀으로 처리합니다.
    func resolveConflict(itemID: String, policy: TransferConflictPolicy) async {
        updateItem(itemID) { item in
            guard item.state == .asking else {
                return
            }
            item.resolvedConflictPolicy = policy
            if policy == .skip {
                item.state = .skipped
                item.completedAt = clock.now()
            } else {
                item.state = .waiting
            }
            item.updatedAt = clock.now()
        }
        refreshBatchStates()
        await persist()
        schedule()
    }

    // MARK: - 설정

    func setPerfLevel(_ level: TransferPerfLevel) async {
        perfLevel = level
        refreshBatchStates()
        await persist()
        schedule()
    }

    func setRateLimits(uploadBytesPerSecond: Int64?, downloadBytesPerSecond: Int64?) async {
        uploadLimitBytesPerSecond = uploadBytesPerSecond
        downloadLimitBytesPerSecond = downloadBytesPerSecond
        await uploadGate.setLimit(uploadBytesPerSecond)
        await downloadGate.setLimit(downloadBytesPerSecond)
        await persist()
    }

    /// 방향별 속도 제한 게이트입니다. 실행기가 공유해 씁니다.
    func rateLimitGate(for direction: TransferDirection) -> TransferRateLimitGate {
        switch direction {
        case .upload:
            uploadGate
        case .download:
            downloadGate
        }
    }

    // MARK: - 조회

    func statistics() -> TransferStatistics {
        var result = TransferStatistics()
        for item in batches.flatMap(\.items) {
            switch item.state {
            case .done:
                result.completedCount += 1
                if item.direction == .upload {
                    result.uploadedBytes += item.transferredBytes
                } else {
                    result.downloadedBytes += item.transferredBytes
                }
            case .failed:
                result.failedCount += 1
            case .skipped:
                result.skippedCount += 1
            case .cancelled:
                result.cancelledCount += 1
            case .waiting, .running, .paused, .asking:
                break
            }
        }
        return result
    }

    /// 완료/실패/건너뜀 항목을 최신순으로 돌려줍니다.
    func history() -> [TransferItem] {
        batches.flatMap(\.items)
            .filter { $0.state == .done || $0.state == .failed || $0.state == .skipped }
            .sorted { ($0.completedAt ?? $0.updatedAt) > ($1.completedAt ?? $1.updatedAt) }
    }

    /// 전체 남은 바이트와 EMA 속도 기준 예상 소요 시간(초)입니다.
    func etaSeconds() -> TimeInterval? {
        let remaining = batches.flatMap(\.items)
            .filter { !$0.state.isTerminal }
            .reduce(Int64(0)) { $0 + max(0, $1.totalBytes - $1.transferredBytes) }
        return etaEstimator.etaSeconds(remainingBytes: remaining)
    }

    // MARK: - 내부 도우미

    /// 멈춘 묶음에서 항목 하나만 다시 시작할 때, 묶음은 풀고 나머지 항목은 멈춘 채로 둡니다.
    private func releaseFromPausedBatch(itemID: String) {
        guard let batchID = findItem(itemID)?.batchID, pausedBatchIDs.remove(batchID) != nil else {
            return
        }
        for item in items(inBatch: batchID) where item.id != itemID {
            autoPausedItemIDs.remove(item.id)
            if item.state == .waiting {
                updateItem(item.id) { $0.state = .paused }
            }
        }
    }

    private func items(inBatch batchID: String) -> [TransferItem] {
        batches.first(where: { $0.id == batchID })?.items ?? []
    }

    private func clearConditionIfIdle(batchID: String) {
        let hasRunning = items(inBatch: batchID).contains { runningTasks[$0.id] != nil }
        if !hasRunning {
            batchConditions[batchID] = nil
        }
    }

    // MARK: - 취소한 다운로드 정리

    /// 전송을 멈추고, 다운로드였으면 덜 받은 파일을 지웁니다.
    ///
    /// 받을 곳은 언제나 새 이름(`이름 (1).ext`)이라 사용자가 원래 가진 파일이 아닙니다.
    /// 실행 중이던 작업이 끝난 뒤에 지워야 마지막 조각이 파일을 다시 만들지 않습니다.
    private func cancelDiscardingPartial(_ item: TransferItem) {
        let running = runningTasks[item.id]
        cancelRunningTask(itemID: item.id)
        guard item.direction == .download, !item.isDirectory, !item.destinationReference.isEmpty else {
            return
        }
        Task {
            await running?.value
            discardPartialDownload(item)
        }
    }

    private func discardPartialDownload(_ item: TransferItem) {
        // 그사이 다시 시도해 받는 중이면 그대로 둡니다.
        if let current = findItem(item.id), current.state != .cancelled {
            return
        }
        let fileManager = FileManager.default
        try? fileManager.removeItem(atPath: item.destinationReference)
        // 폴더째 받다가 모두 끝났는데 받은 파일이 하나도 없으면 만들어 둔 폴더도 지웁니다.
        let depth = item.relativePath.split(separator: "/").count
        guard depth > 1, items(inBatch: item.batchID).allSatisfy(\.state.isTerminal) else {
            return
        }
        var root = URL(fileURLWithPath: item.destinationReference)
        for _ in 1 ..< depth {
            root.deleteLastPathComponent()
        }
        let contents = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])?
            .allObjects as? [URL] ?? []
        let hasFile = contents.contains { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        if !hasFile {
            try? fileManager.removeItem(at: root)
        }
    }
}
