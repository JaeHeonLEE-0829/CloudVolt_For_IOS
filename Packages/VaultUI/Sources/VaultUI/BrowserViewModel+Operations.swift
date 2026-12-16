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

    /// 실제 보관함 목록을 다시 불러와 현재 목록을 교체합니다.
    ///
    /// 실목록 원본이 없으면(`loadItems`가 `nil`) 아무것도 바꾸지
    /// 않습니다. 불러오기에 실패하면 기존 목록을 유지하고 한국어
    /// 오류를 띄웁니다. 현재 폴더가 사라졌으면 루트로 돌아갑니다.
    func refreshItems() async {
        guard !isLoadingItems else {
            return
        }
        isLoadingItems = true
        defer { isLoadingItems = false }
        do {
            let loadedItems = if let loadProgressively = actions.loadItemsProgressively {
                try await loadProgressively { [weak self] partialItems in
                    await self?.applyPartialItems(partialItems)
                }
            } else {
                try await actions.loadItems()
            }
            guard let items = loadedItems else {
                return
            }
            allItems = items
            hasLoadedLiveItems = actions.isLiveDataSource
            hasCompleteLiveListing = actions.isLiveDataSource
            directFolderItems = [:]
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

    /// 전체 순회 중 도착한 누적 부분 목록을 먼저 표시합니다.
    ///
    /// 루트 폴더부터 보이게 해 큰 보관함에서도 스피너만 보이지
    /// 않게 합니다. 최종 목록이 도착하면 `refreshItems()`가
    /// 선택·현재 폴더를 확정합니다.
    ///
    /// 이미 전체 목록이 있으면(다시 불러오기) 부분 목록으로 덮지
    /// 않습니다. 깊은 폴더를 보던 화면이 비지 않게 하기 위해서입니다.
    /// 바로 불러온 폴더의 항목은 부분 목록에 없더라도 유지합니다.
    func applyPartialItems(_ partialItems: [VaultBrowserItem]) {
        guard isLoadingItems, !hasCompleteLiveListing else {
            return
        }
        allItems = mergingDirectFolderItems(into: partialItems)
        hasLoadedLiveItems = actions.isLiveDataSource
        loadCurrentFolderIfNeeded()
    }

    /// 로그아웃 시 목록, 선택, 즐겨찾기를 비웁니다. 이전 계정의 항목이
    /// 다음 로그인 화면에 남지 않게 합니다.
    func clearItems() {
        allItems = []
        hasLoadedLiveItems = false
        hasCompleteLiveListing = false
        directFolderItems = [:]
        folderLoadStates = [:]
        indexAsOf = nil
        favorites = FavoritesEngine()
        selection = BrowserSelection()
        history = BrowserNavigationHistory()
        errorMessage = nil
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

    // 이동/복사 실행은 `BrowserViewModel+MoveJob.swift`가 맡습니다.
    // 충돌 다이얼로그와 대량 작업(VaultJob) 진행률·중단·재개를 포함합니다.

    /// 선택 모드는 유지한 채 선택만 모두 해제합니다(이슈 #16).
    func deselectAll() {
        dragSelectionBase = nil
        selection.clear()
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
