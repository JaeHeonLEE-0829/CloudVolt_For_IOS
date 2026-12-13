import Foundation
import VaultCore

/// 폴더·이동·삭제·즐겨찾기 작업입니다.
@MainActor
public extension BrowserViewModel {
    // MARK: - 폴더/이름/이동/삭제

    func createFolder(named rawName: String) async {
        do {
            let name = try VaultNameValidator.validatedName(
                rawName,
                existingNames: currentItems.map(\.name)
            )
            let folder = try await actions.createFolder(name, currentPath)
            allItems.append(folder)
            errorMessage = nil
        } catch {
            presentError(error)
        }
    }

    func rename(_ item: VaultBrowserItem, to rawName: String) async {
        do {
            let siblings = allItems
                .filter { VaultPath.parent(of: $0.path) == VaultPath.parent(of: item.path) && $0.id != item.id }
                .map(\.name)
            let name = try VaultNameValidator.validatedName(rawName, existingNames: siblings)
            let renamed = try await actions.rename(item, name)
            replaceItem(renamed)
            errorMessage = nil
        } catch {
            presentError(error)
        }
    }

    /// 충돌 계획을 먼저 돌려줍니다. UI는 이 계획으로 확인 다이얼로그를 띄웁니다.
    func movePlan(
        items: [VaultBrowserItem],
        to destinationPath: String,
        policy: MoveConflictPolicy
    ) -> [MovePlanEntry] {
        let destinationItems = allItems.filter { VaultPath.parent(of: $0.path) == destinationPath }
        return MoveConflictPlanner.plan(moving: items, into: destinationItems, policy: policy)
    }

    func move(
        items: [VaultBrowserItem],
        to destinationPath: String,
        policy: MoveConflictPolicy
    ) async {
        let plan = movePlan(items: items, to: destinationPath, policy: policy)
        do {
            try await actions.move(items, destinationPath, policy)
            for entry in plan {
                guard let index = allItems.firstIndex(where: { $0.id == entry.itemID }) else {
                    continue
                }
                if case .mergeIntoFolder = entry.action {
                    // 병합된 폴더 자체는 대상 폴더로 흡수됩니다.
                    allItems.remove(at: index)
                } else {
                    allItems[index].name = entry.destinationName
                    allItems[index].path = VaultPath.appending(entry.destinationName, to: destinationPath)
                }
            }
            selection.clear()
            errorMessage = nil
        } catch {
            presentError(error)
        }
    }

    /// 삭제를 유예 상태로 둡니다. 만료 전에는 실제 삭제 액션을 부르지 않습니다.
    @discardableResult
    func requestDelete(items: [VaultBrowserItem]) -> PendingDeletion {
        let deletion = pendingDeletions.schedule(
            items: items,
            duration: deleteUndoDuration,
            now: clock.now()
        )
        selection.clear()
        scheduleExpiryCheck()
        return deletion
    }

    func undoDelete(id: String) {
        _ = pendingDeletions.undo(id: id)
    }

    /// 만료된 삭제를 실제로 실행합니다. 타이머와 테스트가 함께 씁니다.
    func processExpiredDeletions() async {
        let expired = pendingDeletions.collectExpired(now: clock.now())
        for deletion in expired {
            do {
                try await actions.trash(deletion.items)
                let ids = Set(deletion.items.map(\.id))
                allItems.removeAll { ids.contains($0.id) }
            } catch {
                presentError(error)
            }
        }
    }

    func scheduleExpiryCheck() {
        expiryTask?.cancel()
        let seconds = deleteUndoDuration.seconds
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else {
                return
            }
            await self?.processExpiredDeletions()
        }
    }

    /// 검색 결과에서 원본 폴더로 점프해 항목을 하이라이트 선택합니다.
    func jump(to target: SearchJumpTarget) {
        navigate(to: target.folderPath)
        selection = BrowserSelection(
            selectedIDs: [target.itemID],
            isSelectionMode: selection.isSelectionMode
        )
    }

    // MARK: - 즐겨찾기

    func isFavorite(_ item: VaultBrowserItem) -> Bool {
        favorites.isFavorite(itemID: item.id)
    }

    func toggleFavorite(_ item: VaultBrowserItem) {
        do {
            if let existing = favorites.items.first(where: { $0.itemID == item.id }) {
                try favorites.removeItem(id: existing.id)
            } else {
                _ = try favorites.addItem(
                    itemID: item.id,
                    itemPath: item.path,
                    isDirectory: item.isDirectory,
                    addedAt: clock.now()
                )
            }
            errorMessage = nil
        } catch {
            presentError(error)
        }
    }

    func createFavoriteFolder(named name: String, parentID: String? = nil) {
        do {
            _ = try favorites.createFolder(name: name, parentID: parentID)
            errorMessage = nil
        } catch {
            presentError(error)
        }
    }

    // MARK: - 도우미

    func replaceItem(_ item: VaultBrowserItem) {
        guard let index = allItems.firstIndex(where: { $0.id == item.id }) else {
            return
        }
        let oldPath = allItems[index].path
        allItems[index] = item
        if item.isDirectory, oldPath != item.path {
            for childIndex in allItems.indices where allItems[childIndex].path.hasPrefix(oldPath + "/") {
                allItems[childIndex].path = item.path
                    + String(allItems[childIndex].path.dropFirst(oldPath.count))
            }
        }
    }

    func presentError(_ error: Error) {
        if let localized = error as? LocalizedError, let message = localized.errorDescription {
            errorMessage = message
        } else {
            errorMessage = "문제가 생겼어요. 잠시 후 다시 시도해 주세요."
        }
    }

    func dismissError() {
        errorMessage = nil
    }
}
