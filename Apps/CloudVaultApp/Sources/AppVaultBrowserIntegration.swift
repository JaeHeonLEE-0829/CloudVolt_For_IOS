// swiftlint:disable cyclomatic_complexity function_body_length
import DriveClient
import Foundation
import VaultAppleAdapters
import VaultCore
import VaultCrypto
import VaultUI

/// 실제 Drive 보관함을 탐색기·검색·휴지통·전송 화면에 연결합니다.
///
/// - 탐색기는 연 폴더만 `DriveVaultListing.directItems()`로 조회하고,
///   폴더 생성·이름 변경·이동·복사·휴지통 이동은 Drive 메타데이터
///   API로 수행합니다. 이름은 항상 암호화해 보내고, 충돌 시 자동
///   덮어쓰기는 하지 않습니다(`이름 (1)`로 둘 다 유지하거나 폴더 병합).
/// - 검색은 로컬 이름 색인(FTS5)을 씁니다. `VaultIndexSynchronizer`가 한 번
///   만들고, 그 뒤에는 바뀐 것만 받습니다.
/// - 휴지통은 코어 `VaultTrashEngine`, 전송은 코어 `TransferEngine` +
///   `VaultTransferExecutor`를 씁니다. 전송 큐는 App Group 공유
///   컨테이너에 저장해 앱을 다시 열어도 이어집니다.
///
/// 자격 증명은 호출할 때마다 공유 Keychain에서 읽으므로, 초기 설정이
/// 끝나기 전에 만들어진 뷰 모델도 설정 완료 후 그대로 동작합니다.
@MainActor
extension AppServiceIntegration {
    /// 탐색기 실연동 서비스입니다(캐시됨).
    func browserService() -> DriveVaultBrowserService {
        if let cachedBrowserService {
            return cachedBrowserService
        }
        let service = DriveVaultBrowserService(
            makeClient: {
                try await AppServiceIntegration.makeDriveClient(
                    secretStore: KeychainSecretStore()
                )
            },
            makeCrypt: {
                try await AppServiceIntegration.makeCrypt(
                    secretStore: KeychainSecretStore()
                )
            }
        )
        cachedBrowserService = service
        return service
    }

    /// 로컬 이름 색인입니다(캐시됨). 만들 수 없으면 `nil`입니다.
    func nameIndex() -> VaultNameIndex? {
        if let cachedNameIndex {
            return cachedNameIndex
        }
        let directory = sharedStateDirectory()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        // 0.2.7까지 쓰던 색인은 구조가 달라 이어 쓸 수 없으므로 지웁니다.
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent("name-index.sqlite" + suffix)
            )
        }
        let databaseURL = directory.appendingPathComponent("name-index-2.sqlite")
        AppRecovery.shared.removeIndexIfDamaged(at: databaseURL)
        let index = (try? VaultNameIndex(databaseURL: databaseURL)) ?? (try? VaultNameIndex(databaseURL: nil))
        cachedNameIndex = index
        return index
    }

    /// 이름 색인을 Drive와 맞추는 작업입니다(캐시됨).
    func indexSynchronizer() -> VaultIndexSynchronizer? {
        if let cachedIndexSynchronizer {
            return cachedIndexSynchronizer
        }
        guard let index = nameIndex() else {
            return nil
        }
        let synchronizer = VaultIndexSynchronizer(index: index) {
            try await DriveVaultListing(
                client: AppServiceIntegration.makeDriveClient(secretStore: KeychainSecretStore()),
                crypt: AppServiceIntegration.makeCrypt(secretStore: KeychainSecretStore())
            )
        }
        cachedIndexSynchronizer = synchronizer
        return synchronizer
    }

    /// 뒤에서 이름 색인을 최신으로 맞춥니다. 처음이면 만들고, 그 뒤에는 바뀐 것만 받습니다.
    func syncIndexInBackground() {
        guard !AppRecovery.shared.isSafeMode,
              let synchronizer = indexSynchronizer(), let index = nameIndex()
        else {
            return
        }
        Task(priority: .utility) {
            let startedAt = Date()
            do {
                try await synchronizer.sync()
                let count = try await index.itemCount()
                let seconds = Int(Date().timeIntervalSince(startedAt))
                AppActivityLog.log(category: .index, message: "이름 색인 맞춤 완료 (항목 \(count)개, \(seconds)초)")
            } catch is CancellationError {
                // 로그아웃 등으로 멈춘 것이라 오류가 아닙니다.
            } catch {
                AppActivityLog.logFailure(category: .index, action: "이름 색인 맞추기", error: error)
                if error is NameIndexError, await index.isDamaged() {
                    AppRecovery.shared.markIndexDamaged()
                }
            }
        }
    }

    /// 탐색기 액션입니다. 실제 Drive 보관함에 연결됩니다.
    func makeBrowserActions() -> BrowserActions {
        let service = browserService()
        var actions = BrowserActions(
            isLiveDataSource: true,
            createFolder: { name, parentPath in
                try await service.createFolder(name: name, parentPath: parentPath)
            },
            rename: { item, newName in
                try await service.rename(item: item, newName: newName)
            },
            move: { items, destinationPath, policy in
                try await service.move(
                    items: items,
                    destinationPath: destinationPath,
                    policy: policy
                )
            },
            copy: { items, destinationPath, policy in
                try await service.copy(
                    items: items,
                    destinationPath: destinationPath,
                    policy: policy
                )
            },
            trash: { items in
                try await service.trash(items: items)
            },
            thumbnailData: { [weak self] item, renditionPixelSize in
                guard let self else { return nil }
                return try await thumbnailData(
                    for: item,
                    renditionPixelSize: renditionPixelSize
                )
            },
            openDownloadLocation: { [weak self] record in
                guard let self else { return false }
                return await openDownloadLocation(record)
            }
        )
        if let index = nameIndex() {
            actions.folderPreviewItems = { path in
                await FolderPreviewSelector.selectDeep(folderPath: path) { folder in
                    await (try? index.children(ofFolderPath: folder, limit: 200)) ?? []
                }
            }
            actions.itemsByID = { itemIDs in
                try? await index.items(ids: itemIDs)
            }
            actions.fileCount = { path in
                try? await index.fileCount(underFolderPath: path)
            }
            actions.selectionSummary = { itemIDs in
                try? await index.selectionSummary(selectedIDs: itemIDs)
            }
        }
        actions.storageUsage = { [weak self] in
            guard let quota = try await self?.makeDriveClient()
                .about(fields: "storageQuota(limit,usage)").storageQuota,
                let usage = quota.usage
            else {
                return nil
            }
            return VaultStorageUsage(usedBytes: usage, totalBytes: quota.limit)
        }
        actions.loadFolderItems = { folderID, path in
            try await service.loadFolderItems(folderID: folderID, path: path)
        }
        actions.download = { [weak self] items in
            try await self?.startDownload(items)
        }
        actions.upload = { [weak self] source, path in
            try await self?.startUpload(source, folderPath: path)
        }
        actions.integrity = Self.makeIntegrityActions()
        actions.archiveExtract = makeArchiveExtractActions(service: service)
        return actions
    }

    /// 검색 뷰 모델입니다. 실제 이름 색인에 연결됩니다.
    func makeSearchViewModel() -> SearchViewModel {
        let recentStore = RecentSearchStore(
            fileURL: sharedStateDirectory()
                .appendingPathComponent("recent-searches.json")
        )
        guard let index = nameIndex(), let synchronizer = indexSynchronizer() else {
            // 색인을 만들 수 없으면 샘플 배너가 표시되는 목 액션으로
            // 폴백합니다(실제 데이터인 척하지 않습니다).
            return SearchViewModel(recentStore: recentStore)
        }
        var actions = SearchActions.live(index: index, synchronizer: synchronizer)
        let search = actions.search
        actions.search = { query, scope in
            try await AppActivityLog.logged(
                category: .index,
                action: scope == .entireVault ? "전체 검색" : "폴더 안 검색",
                detail: { ", 결과 \($0.count)개" },
                operation: { try await search(query, scope) }
            )
        }
        let viewModel = SearchViewModel(actions: actions, recentStore: recentStore)
        searchViewModel = viewModel
        return viewModel
    }

    /// 휴지통 뷰 모델입니다. 실제 Drive 휴지통 엔진에 연결됩니다.
    func makeTrashViewModel() -> TrashViewModel {
        let service = browserService()
        let index = nameIndex()
        let makeEngine: @Sendable () async throws -> VaultTrashEngine = {
            var engine = try await service.trashEngine()
            engine.indexedFolders = { folderIDs in
                await (try? index?.items(ids: folderIDs)) ?? []
            }
            return engine
        }
        let actions = TrashActions(
            isLiveDataSource: true,
            load: { onPartial in
                try await AppActivityLog.logged(
                    category: .browser,
                    action: "휴지통 불러오기",
                    detail: { ", 확인 \($0.readCount)개, 표시 \($0.items.count)개\($0.isComplete ? "" : ", 일부 실패")" },
                    operation: { try await makeEngine().loadListing(onPartial: onPartial) }
                )
            },
            restore: { items, policy in
                do {
                    return try await service.trashEngine()
                        .restore(items: items, policy: policy)
                } catch {
                    return AppServiceIntegration.trashFailureResult(items: items, error: error)
                }
            },
            deletePermanently: { items in
                do {
                    return try await service.trashEngine()
                        .deletePermanently(items: items)
                } catch {
                    return AppServiceIntegration.trashFailureResult(items: items, error: error)
                }
            },
            emptyTrash: { onProgress in
                try await makeEngine().emptyTrash(onProgress: onProgress)
            }
        )
        let viewModel = TrashViewModel(actions: actions)
        trashViewModel = viewModel
        return viewModel
    }

    private nonisolated static func trashFailureResult(
        items: [VaultTrashItem],
        error: Error
    ) -> TrashOperationResult {
        let message = (error as? LocalizedError)?.errorDescription
            ?? "휴지통 작업 중 문제가 생겼어요. 잠시 후 다시 시도해 주세요."
        return TrashOperationResult(
            failures: items.map {
                TrashOperationResult.Failure(itemID: $0.id, message: message)
            }
        )
    }

    /// 전송 뷰 모델입니다. 실제 전송 엔진에 연결됩니다.
    ///
    /// 엔진은 자격 증명이 필요해 첫 사용 때 만들고, 저장된 큐를
    /// 복원한 뒤 스케줄링을 재개합니다. 연결 전에는 빈 큐로
    /// 표시되며 샘플 배치는 만들지 않습니다.
    func makeTransferViewModel() -> TransferViewModel {
        var actions = transferEngineBox().makeActions()
        actions.openDestination = { [weak self] batch in
            await self?.openDownloadFolder(of: batch) ?? false
        }
        return TransferViewModel(actions: actions)
    }

    func transferQueueURL() -> URL {
        sharedStateDirectory().appendingPathComponent("transfer-queue.json")
    }

    /// 전송 엔진 박스입니다(캐시됨).
    func transferEngineBox() -> TransferEngineBox {
        let box: TransferEngineBox
        if let cachedTransferEngineBox {
            box = cachedTransferEngineBox
        } else {
            let queueURL = transferQueueURL()
            box = TransferEngineBox {
                let client = try await AppServiceIntegration.makeDriveClient(
                    secretStore: KeychainSecretStore()
                )
                let crypt = try await AppServiceIntegration.makeCrypt(
                    secretStore: KeychainSecretStore()
                )
                let engine = TransferEngine(
                    executor: VaultTransferExecutor(
                        client: client,
                        crypt: crypt,
                        uploadStagingDirectory: AppSharedStorage.uploadStagingDirectory
                    ),
                    store: JSONTransferQueueStore(fileURL: queueURL, documentsPath: URL.documentsDirectory.path) {
                        Task { @MainActor in
                            AppRecovery.shared.report("전송 목록이 깨져 있어 새로 시작했어요. 올리거나 받던 파일이 있었다면 다시 시작해 주세요.")
                        }
                    }
                )
                AppServiceIntegration.restoreDownloadFolderAccess()
                try await engine.restore()
                if await AppRecovery.shared.isSafeMode {
                    await engine.pauseAll()
                }
                await VaultUploadPlanner.removeUnusedCopies(
                    in: AppSharedStorage.uploadStagingDirectory,
                    batches: engine.snapshot().batches
                )
                return engine
            }
            cachedTransferEngineBox = box
        }
        return box
    }
}

/// 전송 엔진을 첫 사용 때 만들어 캐시하는 박스입니다.
///
/// 연결되지 않아 엔진을 만들 수 없으면 빈 큐로 응답하고, 다음
/// 호출에서 다시 시도합니다(초기 설정 완료 후 자동 연결).
actor TransferEngineBox {
    private let makeEngine: @Sendable () async throws -> TransferEngine
    private var cachedEngine: TransferEngine?
    /// 동시 호출이 엔진을 두 번 만들지 않도록 진행 중 생성을 공유합니다.
    private var engineTask: Task<TransferEngine?, Never>?

    init(makeEngine: @escaping @Sendable () async throws -> TransferEngine) {
        self.makeEngine = makeEngine
    }

    private func engine() async -> TransferEngine? {
        if let cachedEngine {
            return cachedEngine
        }
        if let engineTask {
            return await engineTask.value
        }
        let makeEngine = makeEngine
        let task = Task { try? await makeEngine() }
        engineTask = task
        let engine = await task.value
        // 기다리는 사이 로그아웃했으면 버린 엔진을 되살리지 않습니다.
        guard engineTask == task else {
            return nil
        }
        if let engine {
            cachedEngine = engine
        } else {
            // 연결 전 실패는 다음 호출에서 다시 시도합니다.
            engineTask = nil
        }
        return engine
    }

    /// 다음 호출에서 새 자격 증명으로 엔진을 다시 만들게 합니다.
    func reset() {
        cachedEngine = nil
        engineTask = nil
    }

    /// 전송을 멈추고 대기열을 비운 뒤 엔진을 버립니다. 버릴 엔진이 없었으면 `false`입니다.
    func discard() async throws -> Bool {
        let task = engineTask
        reset()
        guard let engine = await task?.value else {
            return false
        }
        try await engine.discardAll()
        return true
    }

    /// 상태별 개수입니다. 진단 리포트 때문에 엔진을 새로 만들지는 않습니다.
    func diagnosticText() async -> String? {
        await cachedEngine?.snapshot().diagnosticText
    }

    /// 엔진을 미리 만듭니다. 새 사본을 만들기 전에 남은 사본 정리를 끝내 둡니다.
    func prepare() async throws {
        guard await engine() != nil else {
            throw AppServiceError.notConnected
        }
    }

    /// 배치를 큐에 넣습니다. 연결 전이라 엔진이 없으면 오류를 던집니다.
    func enqueue(_ batch: TransferBatch) async throws {
        guard let engine = await engine() else {
            throw AppServiceError.notConnected
        }
        await engine.enqueue(batch: batch)
    }

    /// 실제 엔진 액션입니다. 엔진이 없으면 빈 큐로 응답합니다.
    nonisolated func makeActions() -> TransferActions {
        TransferActions(
            isLiveDataSource: true,
            snapshot: {
                guard let engine = await self.engine() else {
                    return TransferQueueSnapshot(
                        batches: [],
                        perfLevel: .normal,
                        uploadLimitBytesPerSecond: nil,
                        downloadLimitBytesPerSecond: nil,
                        isPaused: false
                    )
                }
                return await engine.snapshot()
            },
            statistics: {
                guard let engine = await self.engine() else {
                    return TransferStatistics(
                        completedCount: 0,
                        failedCount: 0,
                        skippedCount: 0,
                        cancelledCount: 0,
                        uploadedBytes: 0,
                        downloadedBytes: 0
                    )
                }
                return await engine.statistics()
            },
            etaSeconds: {
                guard let engine = await self.engine() else { return nil }
                return await engine.etaSeconds()
            },
            pauseAll: {
                if let engine = await self.engine() {
                    await engine.pauseAll()
                }
            },
            resumeAll: {
                if let engine = await self.engine() {
                    await engine.resumeAll()
                }
            },
            pauseBatch: { batchID in
                if let engine = await self.engine() {
                    await engine.pause(batchID: batchID)
                }
            },
            resumeBatch: { batchID in
                if let engine = await self.engine() {
                    await engine.resume(batchID: batchID)
                }
            },
            cancelBatch: { batchID in
                if let engine = await self.engine() {
                    await engine.cancel(batchID: batchID)
                }
            },
            pauseItem: { itemID in
                if let engine = await self.engine() {
                    await engine.pause(itemID: itemID)
                }
            },
            resumeItem: { itemID in
                if let engine = await self.engine() {
                    await engine.resume(itemID: itemID)
                }
            },
            cancelItem: { itemID in
                if let engine = await self.engine() {
                    await engine.cancel(itemID: itemID)
                }
            },
            retryItem: { itemID in
                if let engine = await self.engine() {
                    await engine.retry(itemID: itemID)
                }
            },
            retryFailed: {
                if let engine = await self.engine() {
                    await engine.retryFailed()
                }
            },
            moveToFront: { itemID in
                if let engine = await self.engine() {
                    await engine.moveToFront(itemID: itemID)
                }
            },
            clearCompleted: {
                if let engine = await self.engine() {
                    await engine.clearCompleted()
                }
            },
            resolveConflict: { itemID, policy in
                if let engine = await self.engine() {
                    await engine.resolveConflict(itemID: itemID, policy: policy)
                }
            },
            setPerfLevel: { level in
                if let engine = await self.engine() {
                    await engine.setPerfLevel(level)
                }
            },
            setRateLimits: { upload, download in
                if let engine = await self.engine() {
                    await engine.setRateLimits(
                        uploadBytesPerSecond: upload,
                        downloadBytesPerSecond: download
                    )
                }
            }
        )
    }
}

// swiftlint:enable cyclomatic_complexity function_body_length
