// swiftlint:disable opening_brace
import Foundation
import VaultCore

/// 이동 & 복사 충돌 해결과 대량 작업(`VaultJob`) 실행입니다.
///
/// 규칙:
/// - 같은 이름이 있으면 자동 덮어쓰기를 하지 않고 항상
///   `pendingMoveConflict`로 사용자에게 묻습니다.
/// - 선택지는 `둘 다 유지(이름 (1).ext)`와 `폴더 병합`뿐입니다.
/// - 실행은 항목 단위 `VaultJob`으로 진행되며 멈추기/재개/취소가
///   가능합니다. 멈춘 작업은 남은 항목부터 이어서 처리합니다.
@MainActor
public extension BrowserViewModel {
    // MARK: - 요청과 충돌 해결

    /// 이동/복사를 요청합니다. 충돌이 있으면 다이얼로그 대기 상태가
    /// 되고, 없으면 곧바로 작업을 시작합니다.
    func requestMoveOrCopy(
        items: [VaultBrowserItem],
        to destinationPath: String,
        operation: VaultJobOperation
    ) {
        // 새 작업으로 바꾸면 남은 항목이 말없이 빠지므로 먼저 끝내게 합니다.
        guard moveJob?.state.isActive != true else {
            errorMessage = "아직 끝나지 않은 이동·복사가 있어요. 끝나거나 취소한 뒤 다시 시도해 주세요."
            return
        }
        let destination = VaultPath.normalized(destinationPath)
        let targets = validatedTargets(items, destinationPath: destination, operation: operation)
        guard !targets.isEmpty else {
            return
        }
        // 아직 열지 않은 폴더면 먼저 불러와야 겹치는 이름을 빠짐없이 알 수 있습니다.
        if actions.loadFolderItems != nil, folderLoadStates[destination] != .loaded {
            Task {
                while folderLoadStates[destination] == .loading {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if folderLoadStates[destination] != .loaded {
                    await loadFolderDirectly(path: destination)
                }
                guard folderLoadStates[destination] == .loaded else {
                    errorMessage = "\(operation.koreanTitle)할 폴더를 확인하지 못해 시작하지 않았어요. "
                        + "연결을 확인하고 다시 시도해 주세요."
                    return
                }
                requestMoveOrCopy(items: items, to: destination, operation: operation)
            }
            return
        }
        let keepBothPlan = movePlan(items: targets, to: destination, policy: .keepBoth)
        if keepBothPlan.contains(where: \.isConflict) {
            pendingMoveConflict = PendingMoveConflict(
                operation: operation,
                items: targets,
                destinationPath: destination,
                keepBothPlan: keepBothPlan,
                mergePlan: movePlan(items: targets, to: destination, policy: .merge)
            )
            return
        }
        startMoveJob(items: targets, to: destination, operation: operation, policy: .keepBoth)
    }

    /// 충돌 다이얼로그에서 고른 정책으로 작업을 시작합니다.
    func resolvePendingMoveConflict(policy: MoveConflictPolicy) {
        guard let pending = pendingMoveConflict else {
            return
        }
        pendingMoveConflict = nil
        startMoveJob(
            items: pending.items,
            to: pending.destinationPath,
            operation: pending.operation,
            policy: policy
        )
    }

    /// 충돌 다이얼로그를 취소합니다. 아무것도 옮기지 않습니다.
    func cancelPendingMoveConflict() {
        pendingMoveConflict = nil
    }

    /// 정책이 이미 정해진 이동입니다. 작업이 끝날 때까지 기다립니다.
    func move(
        items: [VaultBrowserItem],
        to destinationPath: String,
        policy: MoveConflictPolicy
    ) async {
        await performMoveOrCopy(
            items: items,
            to: destinationPath,
            operation: .move,
            policy: policy
        )
    }

    /// 정책이 이미 정해진 복사입니다. 작업이 끝날 때까지 기다립니다.
    func copy(
        items: [VaultBrowserItem],
        to destinationPath: String,
        policy: MoveConflictPolicy
    ) async {
        await performMoveOrCopy(
            items: items,
            to: destinationPath,
            operation: .copy,
            policy: policy
        )
    }

    // MARK: - 작업 제어

    /// `[멈추기]`입니다. 처리 중인 항목까지만 마치고 멈춥니다.
    func pauseMoveJob() {
        guard var job = moveJob else {
            return
        }
        _ = job.pause(now: clock.now())
        moveJob = job
    }

    /// 멈춘 작업을 남은 항목부터 재개합니다.
    func resumeMoveJob() {
        guard let job = moveJob, job.canResume else {
            return
        }
        spawnMoveJobRunner()
    }

    /// 남은 항목을 건너뛰고 작업을 취소합니다.
    func cancelMoveJob() {
        guard var job = moveJob else {
            return
        }
        _ = job.cancel(now: clock.now())
        moveJob = job
    }

    /// 실패한 항목만 다시 시도합니다.
    func retryFailedMoveJob() {
        guard var job = moveJob, job.retryFailed(now: clock.now()) else {
            return
        }
        moveJob = job
        spawnMoveJobRunner()
    }

    /// 끝난 작업 배너를 닫습니다. 진행 중 작업은 닫지 않습니다.
    func dismissMoveJob() {
        guard let job = moveJob, !job.state.isActive else {
            return
        }
        moveJob = nil
    }

    // MARK: - 실행

    func startMoveJob(
        items: [VaultBrowserItem],
        to destinationPath: String,
        operation: VaultJobOperation,
        policy: MoveConflictPolicy
    ) {
        moveJob = makeJob(
            items: items,
            destinationPath: destinationPath,
            operation: operation,
            policy: policy
        )
        spawnMoveJobRunner()
    }

    func performMoveOrCopy(
        items: [VaultBrowserItem],
        to destinationPath: String,
        operation: VaultJobOperation,
        policy: MoveConflictPolicy
    ) async {
        let destination = VaultPath.normalized(destinationPath)
        let targets = validatedTargets(items, destinationPath: destination, operation: operation)
        guard !targets.isEmpty else {
            return
        }
        moveJob = makeJob(
            items: targets,
            destinationPath: destination,
            operation: operation,
            policy: policy
        )
        await runMoveJob()
    }

    private func makeJob(
        items: [VaultBrowserItem],
        destinationPath: String,
        operation: VaultJobOperation,
        policy: MoveConflictPolicy
    ) -> VaultJob {
        let destinationItems = allItems.filter {
            VaultPath.parent(of: $0.path) == destinationPath
        }
        return VaultJob.make(
            operation: operation,
            items: items,
            destinationPath: destinationPath,
            destinationItems: destinationItems,
            policy: policy,
            now: clock.now()
        )
    }

    private func spawnMoveJobRunner() {
        guard moveJobTask == nil else {
            // 멈추기 직후 재개처럼 러너가 아직 정리 중이면, 종료
            // 시점에 이어서 시작하도록 요청을 남겨 둡니다.
            moveJobResumeRequested = true
            return
        }
        moveJobTask = Task { [weak self] in
            await self?.runMoveJob()
            guard let self else {
                return
            }
            moveJobTask = nil
            if moveJobResumeRequested {
                moveJobResumeRequested = false
                if let job = moveJob, job.canResume {
                    spawnMoveJobRunner()
                }
            }
        }
    }

    /// 작업 루프입니다. 멈춤/취소 상태가 되면 다음 항목을 시작하지
    /// 않고 빠져나오므로, 재개 시 남은 항목부터 이어집니다.
    func runMoveJob() async {
        guard var job = moveJob, job.start(now: clock.now()) else {
            return
        }
        moveJob = job
        let jobID = job.id
        selection.clear()
        while true {
            guard var current = moveJob, current.id == jobID, current.state == .running,
                  let entry = current.beginNextEntry(now: clock.now())
            else {
                break
            }
            moveJob = current
            do {
                switch current.operation {
                case .move:
                    try await actions.move([entry.item], current.destinationPath, current.policy)
                case .copy:
                    try await actions.copy([entry.item], current.destinationPath, current.policy)
                }
                applyJobEntryLocally(entry, operation: current.operation, destinationPath: current.destinationPath)
                mutateMoveJob(id: jobID) { $0.markDone(itemID: entry.id, now: clock.now()) }
                errorMessage = nil
            } catch {
                mutateMoveJob(id: jobID) {
                    $0.markFailed(
                        itemID: entry.id,
                        message: failureMessage(for: error),
                        now: clock.now()
                    )
                }
            }
        }
        // 실제 보관함에서는 복사본의 임시 ID 등을 서버 목록으로
        // 확정합니다. 멈춘 작업은 재개 후 끝날 때 다시 맞춥니다.
        if actions.isLiveDataSource, let job = moveJob, job.id == jobID, !job.state.isActive {
            await refreshItems()
        }
    }

    /// 취소하고 새로 시작한 작업에 앞 작업의 늦은 결과를 적지 않습니다.
    private func mutateMoveJob(id: String, _ mutate: (inout VaultJob) -> Void) {
        guard var job = moveJob, job.id == id else {
            return
        }
        mutate(&job)
        moveJob = job
    }

    private func failureMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError,
           let message = localized.errorDescription
        {
            return message
        }
        return "항목을 처리하지 못했어요. 잠시 후 다시 시도해 주세요."
    }

    /// 자기 자신/하위 폴더로 옮기는 요청과 이미 대상 폴더에 있는
    /// 이동 항목을 걸러냅니다. 복사는 같은 폴더 복제(`이름 (1)`)를
    /// 허용합니다.
    private func validatedTargets(
        _ items: [VaultBrowserItem],
        destinationPath: String,
        operation: VaultJobOperation
    ) -> [VaultBrowserItem] {
        var seenIDs = Set<String>()
        var targets: [VaultBrowserItem] = []
        for item in items where seenIDs.insert(item.id).inserted {
            if item.isDirectory,
               destinationPath == item.path || destinationPath.hasPrefix(item.path + "/")
            {
                errorMessage = "폴더를 자기 자신이나 그 안쪽으로 옮길 수 없어요."
                return []
            }
            if operation == .move, VaultPath.parent(of: item.path) == destinationPath {
                continue
            }
            targets.append(item)
        }
        if targets.isEmpty, errorMessage == nil, operation == .move, !items.isEmpty {
            errorMessage = "이미 그 폴더에 있는 항목이에요."
        }
        return targets
    }

    // MARK: - 로컬 반영

    /// 실제 작업 성공 후 로컬 목록을 계획대로 맞춥니다. 하위 항목
    /// 경로도 함께 따라갑니다.
    private func applyJobEntryLocally(
        _ entry: VaultJobEntry,
        operation: VaultJobOperation,
        destinationPath: String
    ) {
        guard let source = allItems.first(where: { $0.id == entry.item.id }) else {
            return
        }
        if entry.mergesIntoFolder {
            applyMergeLocally(
                source: source,
                operation: operation,
                destinationPath: destinationPath,
                destinationName: entry.destinationName
            )
            return
        }
        let newPath = VaultPath.appending(entry.destinationName, to: destinationPath)
        switch operation {
        case .move:
            renameSubtree(rootID: source.id, oldPath: source.path, newName: entry.destinationName, newPath: newPath)
        case .copy:
            duplicateSubtree(source: source, newName: entry.destinationName, newPath: newPath)
        }
    }

    private func renameSubtree(rootID: String, oldPath: String, newName: String, newPath: String) {
        for index in allItems.indices {
            if allItems[index].id == rootID {
                allItems[index].name = newName
                allItems[index].path = newPath
            } else if allItems[index].path.hasPrefix(oldPath + "/") {
                allItems[index].path = newPath
                    + String(allItems[index].path.dropFirst(oldPath.count))
            }
        }
    }

    private func duplicateSubtree(source: VaultBrowserItem, newName: String, newPath: String) {
        let subtree = subtreeItems(of: source)
        for item in subtree {
            var copy = item
            copy.id = "copy-\(UUID().uuidString)"
            copy.lastDownloadLocation = nil
            if item.id == source.id {
                copy.name = newName
                copy.path = newPath
            } else {
                copy.path = newPath + String(item.path.dropFirst(source.path.count))
            }
            allItems.append(copy)
        }
    }

    /// 폴더 병합의 로컬 반영입니다. 하위 항목을 대상 폴더 아래로
    /// 옮기거나(이동) 복제하며(복사), 이름이 겹치는 하위 항목은
    /// `이름 (1).ext`로 바꿔 기존 항목을 덮어쓰지 않습니다.
    private func applyMergeLocally(
        source: VaultBrowserItem,
        operation: VaultJobOperation,
        destinationPath: String,
        destinationName: String
    ) {
        let targetFolderPath = VaultPath.appending(destinationName, to: destinationPath)
        let descendants = subtreeItems(of: source).filter { $0.id != source.id }
        var newPathByOldPath: [String: String] = [source.path: targetFolderPath]
        // 얕은 항목부터 처리해 부모 경로 매핑을 먼저 확정합니다.
        let ordered = descendants.sorted {
            VaultPath.segments(of: $0.path).count < VaultPath.segments(of: $1.path).count
        }
        for descendant in ordered {
            let parentOldPath = VaultPath.parent(of: descendant.path)
            let parentNewPath = newPathByOldPath[parentOldPath] ?? targetFolderPath
            let siblingNames = allItems
                .filter { VaultPath.parent(of: $0.path) == parentNewPath && $0.id != descendant.id }
                .map(\.name)
            let placedName = MoveConflictPlanner.uniqueName(
                for: descendant.name,
                existingNames: siblingNames
            )
            let placedPath = VaultPath.appending(placedName, to: parentNewPath)
            newPathByOldPath[descendant.path] = placedPath
            switch operation {
            case .move:
                if let index = allItems.firstIndex(where: { $0.id == descendant.id }) {
                    allItems[index].name = placedName
                    allItems[index].path = placedPath
                }
            case .copy:
                var copy = descendant
                copy.id = "copy-\(UUID().uuidString)"
                copy.name = placedName
                copy.path = placedPath
                copy.lastDownloadLocation = nil
                allItems.append(copy)
            }
        }
        if operation == .move {
            // 병합된 원본 폴더 자체는 대상 폴더로 흡수됩니다.
            allItems.removeAll { $0.id == source.id }
        }
    }

    private func subtreeItems(of root: VaultBrowserItem) -> [VaultBrowserItem] {
        allItems.filter { $0.id == root.id || $0.path.hasPrefix(root.path + "/") }
    }
}

// swiftlint:enable opening_brace
