import Foundation
import VaultCore

/// 폴더·이동·삭제·즐겨찾기 작업입니다.
@MainActor
public extension BrowserViewModel {
    /// Share 폴더 피커 스냅샷 게시용 폴더 경로 목록입니다.
    ///
    /// 실목록 연동 전 목 항목(`mock-` 접두사)은 제외합니다. 앱 루트는
    /// 이 값이 바뀔 때 `publishFolderSnapshot`을 호출하세요.
    var publishableFolderPaths: [String] {
        folderTree
            .filter { !$0.id.hasPrefix("mock-") }
            .map(\.path)
    }

    // MARK: - 실제 목록 불러오기

    /// 샘플(목) 데이터 화면인지 여부입니다. 실제 보관함에 연결되지
    /// 않았으면 화면에 샘플 데이터 배너를 표시합니다.
    var showsSampleDataBanner: Bool {
        !actions.isLiveDataSource
    }

    /// 보관함 목록을 다시 불러옵니다.
    ///
    /// 실제 보관함은 맨 위와 지금 연 폴더만 다시 읽고, 나머지 폴더는 열 때
    /// 다시 읽습니다. 전체를 읽으면 큰 보관함에서 한 시간 가까이 걸립니다(이슈 #12).
    /// 실패하면 기존 목록을 유지하고 한국어 오류를 띄웁니다.
    func refreshItems() async {
        guard !isLoadingItems else {
            return
        }
        isLoadingItems = true
        defer { isLoadingItems = false }
        guard actions.loadFolderItems == nil else {
            folderLoadStates = folderLoadStates.filter { $0.value == .loading }
            await loadFolderDirectly(path: VaultPath.root)
            if currentPath != VaultPath.root {
                await loadFolderDirectly(path: currentPath)
            }
            selection.retainOnly(existingIDs: Set(allItems.map(\.id)))
            return
        }
        do {
            guard let items = try await actions.loadItems() else {
                return
            }
            allItems = items
            hasLoadedLiveItems = actions.isLiveDataSource
            folderLoadStates = [:]
            indexAsOf = clock.now()
            selection.retainOnly(existingIDs: Set(items.map(\.id)))
            let currentFolderExists = currentPath == VaultPath.root
                || items.contains { $0.isDirectory && $0.path == currentPath }
            if !currentFolderExists {
                history.navigate(to: VaultPath.root)
            }
            errorMessage = nil
        } catch {
            presentError(error)
        }
    }

    /// 로그아웃 시 목록, 선택, 즐겨찾기를 비웁니다. 이전 계정의 항목이
    /// 다음 로그인 화면에 남지 않게 합니다.
    func clearItems() {
        allItems = []
        hasLoadedLiveItems = false
        folderLoadStates = [:]
        indexAsOf = nil
        favorites = FavoritesEngine()
        FavoritesEngine.forgetStoredCopies(if: persistsPreferences)
        favoriteItems = [:]
        missingFavoriteIDs = []
        hiddenItems = [:]
        selection = BrowserSelection()
        history = BrowserNavigationHistory()
        errorMessage = nil
        // 이전 계정의 삭제·이동이 다음 계정에서 이어지거나 파일 이름이 배너에 남지 않게 합니다.
        expiryTask?.cancel()
        expiryTask = nil
        pendingDeletions = PendingDeletionManager()
        deleteConfirmationItems = []
        pendingMoveConflict = nil
        moveJob = nil
        downloadRecords = [:]
        downloadNotice = nil
        integrity?.reset()
    }

    // MARK: - 썸네일·최근 다운로드 위치

    /// 폴더 타일·호버 미리보기 썸네일 데이터입니다. 없으면 `nil`입니다.
    func thumbnailData(
        for item: VaultBrowserItem,
        renditionPixelSize: Int = 256
    ) async -> Data? {
        try? await actions.thumbnailData(item, renditionPixelSize)
    }

    // MARK: - 최근 다운로드 위치

    /// 항목의 최근 다운로드 기록입니다. 기록이 없으면 항목에 저장된
    /// 표시 문자열로 만든 표시 전용 기록을 돌려줍니다.
    func recentDownload(for item: VaultBrowserItem) -> RecentDownloadRecord? {
        if let record = downloadRecords[item.id] {
            return record
        }
        guard let location = item.lastDownloadLocation, !location.isEmpty else {
            return nil
        }
        return RecentDownloadRecord(itemID: item.id, locationDisplay: location)
    }

    /// 다운로드 완료 시 위치를 기록합니다. 로컬 메타데이터만 바꿉니다.
    func recordDownload(
        item: VaultBrowserItem,
        locationDisplay: String,
        localPath: String? = nil,
        at date: Date? = nil
    ) {
        let record = RecentDownloadRecord(
            itemID: item.id,
            locationDisplay: locationDisplay,
            localPath: localPath,
            downloadedAt: date ?? clock.now()
        )
        downloadRecords[item.id] = record
        if let index = allItems.firstIndex(where: { $0.id == item.id }) {
            allItems[index].lastDownloadLocation = locationDisplay
        }
    }

    /// 최근 다운로드 위치를 바로 엽니다. 열지 못하면 한국어 오류를 띄웁니다.
    func openRecentDownload(for item: VaultBrowserItem) async {
        guard let record = recentDownload(for: item), record.canOpen else {
            errorMessage = "이 항목의 다운로드 위치를 바로 열 수 없어요."
            return
        }
        let opened = await actions.openDownloadLocation(record)
        if !opened {
            errorMessage = "다운로드 위치를 열지 못했어요. 파일 앱에서 직접 확인해 주세요."
        }
    }

    // MARK: - 폴더/이름/이동/삭제

    func createFolder(named rawName: String) async {
        do {
            let name = try VaultNameValidator.validatedName(
                rawName,
                // 숨긴 항목과 이름이 겹쳐도 알려 줍니다.
                existingNames: currentItems.map(\.name)
                    + children(of: currentPath).filter { hiddenItems[$0.id] != nil }.map(\.name)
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

    // 이동/복사 실행은 `BrowserViewModel+MoveJob.swift`가 맡습니다.
    // 충돌 다이얼로그와 대량 작업(VaultJob) 진행률·중단·재개를 포함합니다.

    /// 선택 모드는 유지한 채 선택만 모두 해제합니다(이슈 #16).
    func deselectAll() {
        dragSelectionBase = nil
        selection.clear()
    }

    /// 길게 눌러 여는 메뉴의 대상입니다. 누른 항목이 선택에 들어 있으면 선택 전체이고,
    /// 아니면 그 항목 하나입니다.
    func menuTargets(for item: VaultBrowserItem) -> [VaultBrowserItem] {
        menuTargetCount(for: item) > 1 ? selectedItems : [item]
    }

    /// 메뉴 문구에 쓸 대상 개수입니다. 줄마다 불리므로 목록을 훑지 않습니다.
    func menuTargetCount(for item: VaultBrowserItem) -> Int {
        selection.isSelectionMode && selection.isSelected(item.id) ? selection.count : 1
    }

    /// 삭제 확인 창을 띄울 항목을 정합니다(이슈 #24). 화면의 모든 삭제
    /// 버튼은 이 함수를 거쳐, 확인 없이 바로 삭제되지 않게 합니다.
    func askToDelete(items: [VaultBrowserItem]) {
        guard !items.isEmpty else {
            return
        }
        deleteConfirmationItems = items
    }

    /// 확인 창에서 삭제를 누른 경우입니다. 기다리던 항목이 없으면 `nil`입니다.
    @discardableResult
    func confirmPendingDelete() -> PendingDeletion? {
        let items = deleteConfirmationItems
        deleteConfirmationItems = []
        guard !items.isEmpty else {
            return nil
        }
        return requestDelete(items: items)
    }

    /// 확인 창에서 취소한 경우입니다.
    func cancelPendingDelete() {
        deleteConfirmationItems = []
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
            // Drive가 답할 때까지 지운 항목이 목록에 다시 나타나지 않게 먼저 뺍니다.
            let removed = removeSubtrees(of: deletion.items)
            do {
                try await actions.trash(deletion.items)
                removeSubtrees(of: deletion.items)
            } catch {
                // 그사이 로그아웃해 목록을 비웠으면 이전 계정의 항목을 되살리지 않습니다.
                if !actions.isLiveDataSource || !allItems.isEmpty {
                    let existingIDs = Set(allItems.map(\.id))
                    allItems.append(contentsOf: removed.filter { !existingIDs.contains($0.id) })
                }
                presentError(error)
                // 여러 개 중 일부만 옮겨졌을 수 있어 실제 목록에 맞춥니다.
                if actions.isLiveDataSource {
                    await refreshItems()
                }
            }
        }
    }

    /// 항목과, 폴더면 그 안의 항목까지 목록에서 뺍니다. 뺀 항목을 돌려줍니다.
    @discardableResult
    private func removeSubtrees(of items: [VaultBrowserItem]) -> [VaultBrowserItem] {
        let ids = Set(items.map(\.id))
        let prefixes = items.filter(\.isDirectory).map { $0.path + "/" }
        let removed = allItems.filter { item in
            ids.contains(item.id) || prefixes.contains { item.path.hasPrefix($0) }
        }
        let removedIDs = Set(removed.map(\.id))
        allItems.removeAll { removedIDs.contains($0.id) }
        return removed
    }

    /// 가장 먼저 끝나는 유예에 맞춰 실제 삭제를 예약합니다.
    func scheduleExpiryCheck() {
        expiryTask?.cancel()
        expiryTask = nil
        let now = clock.now()
        guard let seconds = pendingDeletions.pending.map({ $0.remainingSeconds(now: now) }).min() else {
            return
        }
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else {
                return
            }
            // 여기서부터는 새 삭제 요청이 와도 보내던 요청이 취소되지 않아야 합니다.
            expiryTask = nil
            await processExpiredDeletions()
            if expiryTask == nil {
                scheduleExpiryCheck()
            }
        }
    }

    /// 검색 결과에서 원본 폴더로 점프해 항목을 하이라이트 선택합니다.
    func jump(to target: SearchJumpTarget) {
        navigate(to: target.folderPath)
        select(target, isSelectionMode: selection.isSelectionMode)
    }

    /// 이동한 폴더에서 그 항목을 골라 둡니다.
    ///
    /// 폴더를 불러온 뒤에 올라온 항목은 목록에 아직 없으므로 그 폴더를 다시 불러옵니다.
    func select(_ target: SearchJumpTarget, isSelectionMode: Bool) {
        selection = BrowserSelection(selectedIDs: [target.itemID], isSelectionMode: isSelectionMode)
        if !allItems.contains(where: { $0.id == target.itemID }) {
            Task { await loadFolderDirectly(path: target.folderPath) }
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

extension DeleteUndoDuration {
    private static let storageKey = "browser.deleteUndoSeconds"

    func saveToStorage(if enabled: Bool) {
        if enabled {
            UserDefaults.standard.set(rawValue, forKey: Self.storageKey)
        }
    }

    static func restoredFromStorage(if enabled: Bool) -> DeleteUndoDuration {
        guard enabled else {
            return .default
        }
        return DeleteUndoDuration(rawValue: UserDefaults.standard.integer(forKey: storageKey)) ?? .default
    }
}
