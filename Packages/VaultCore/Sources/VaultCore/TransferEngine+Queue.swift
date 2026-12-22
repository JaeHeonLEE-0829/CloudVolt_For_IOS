import Foundation

/// `TransferEngine`의 복원·등록 연산입니다.
public extension TransferEngine {
    // MARK: - 복원·스냅샷

    /// 저장소에서 큐를 복원합니다.
    ///
    /// 실행 중이던 항목은 `waiting`으로 되돌려 이어서 전송할 수 있게 하고,
    /// `asking`/`paused` 항목은 그대로 유지합니다. 전체 일시정지가 아니었다면
    /// 복원 직후 스케줄링을 재개합니다.
    ///
    /// 저장소를 읽지 못하면 오류를 던집니다. 빈 큐로 넘어가면 남은 전송을 덮어쓰게 됩니다.
    func restore() async throws {
        guard let store, let snapshot = try await store.load() else {
            return
        }
        batches = snapshot.batches
        perfLevel = snapshot.perfLevel
        uploadLimitBytesPerSecond = snapshot.uploadLimitBytesPerSecond
        downloadLimitBytesPerSecond = snapshot.downloadLimitBytesPerSecond
        isPaused = snapshot.isPaused
        itemOrder = [:]
        nextOrder = 0
        pausedBatchIDs = []
        batchConditions = [:]
        for batchIndex in batches.indices {
            if !isPaused, batches[batchIndex].state == .paused {
                pausedBatchIDs.insert(batches[batchIndex].id)
            }
            for itemIndex in batches[batchIndex].items.indices {
                let item = batches[batchIndex].items[itemIndex]
                itemOrder[item.id] = nextOrder
                nextOrder += 1
                if item.state == .running {
                    batches[batchIndex].items[itemIndex].state = .waiting
                }
            }
        }
        await uploadGate.setLimit(uploadLimitBytesPerSecond)
        await downloadGate.setLimit(downloadLimitBytesPerSecond)
        refreshBatchStates()
        schedule()
    }

    func snapshot() -> TransferQueueSnapshot {
        refreshBatchStates()
        return makeSnapshot()
    }

    // MARK: - 등록

    func enqueue(batch: TransferBatch) async {
        var batch = batch
        registerItems(in: &batch)
        batches.append(batch)
        refreshBatchStates()
        await persist()
        schedule()
    }

    /// 스캔 중인 배치를 만들고 배치 ID를 돌려줍니다.
    @discardableResult
    func beginScanning(direction: TransferDirection, title: String) -> String {
        let batch = TransferBatch(direction: direction, title: title, state: .scanning)
        batches.append(batch)
        persistSoon()
        return batch.id
    }

    /// 스캔 결과를 배치에 넣습니다. 확인이 필요한 항목이 있으면 배치는 `asking`에서 멈춥니다.
    func finishScanning(batchID: String, items: [TransferItem]) async {
        guard let index = batches.firstIndex(where: { $0.id == batchID }) else {
            return
        }
        batches[index].items = items
        registerItems(in: &batches[index])
        refreshBatchStates()
        await persist()
        schedule()
    }

    // MARK: - 영속

    internal func makeSnapshot() -> TransferQueueSnapshot {
        TransferQueueSnapshot(
            batches: batches,
            perfLevel: perfLevel,
            uploadLimitBytesPerSecond: uploadLimitBytesPerSecond,
            downloadLimitBytesPerSecond: downloadLimitBytesPerSecond,
            isPaused: isPaused
        )
    }

    /// 지금 상태가 저장될 때까지 기다립니다.
    internal func persist() async {
        enqueueSave()
        let revision = saveRevision
        while savedRevision < revision, let saveChain {
            await saveChain.value
        }
    }

    internal func persistSoon() {
        enqueueSave()
    }

    private func enqueueSave() {
        guard let store, !isDiscarded else {
            return
        }
        refreshBatchStates()
        saveRevision += 1
        let revision = saveRevision
        let previous = saveChain
        saveChain = Task { [self] in
            await previous?.value
            // 기다리는 사이 새 저장이 예약됐으면 그쪽에서 한 번만 씁니다.
            guard revision == saveRevision else {
                return
            }
            try? await store.save(makeStoredSnapshot())
            savedRevision = revision
        }
    }

    /// 전체나 묶음을 멈추며 함께 멈춘 항목은 `waiting`으로 저장합니다.
    /// `paused`로 남기면 앱을 다시 연 뒤 "모두 재개"가 되살릴 항목을 알 수 없습니다.
    private func makeStoredSnapshot() -> TransferQueueSnapshot {
        var snapshot = makeSnapshot()
        guard !autoPausedItemIDs.isEmpty else {
            return snapshot
        }
        for batchIndex in snapshot.batches.indices {
            // 전체와 묶음을 모두 멈췄으면 묶음 쪽 멈춤이 남도록 그대로 둡니다.
            if isPaused, pausedBatchIDs.contains(snapshot.batches[batchIndex].id) {
                continue
            }
            snapshot.batches[batchIndex].items = snapshot.batches[batchIndex].items.map { item in
                var item = item
                if item.state == .paused, autoPausedItemIDs.contains(item.id) {
                    item.state = .waiting
                }
                return item
            }
        }
        return snapshot
    }
}
