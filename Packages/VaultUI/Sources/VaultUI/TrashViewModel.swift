import Foundation
import Observation
import VaultCore

/// 휴지통 작업 경계입니다. 기본값은 목 데이터, 실연동은 휴지통 엔진을 씁니다.
public struct TrashActions: Sendable {
    /// 실제 Drive 휴지통에 연결된 액션인지 여부입니다.
    /// `false`이면 화면은 샘플 데이터 배너를 표시합니다.
    public var isLiveDataSource: Bool
    /// 읽는 동안 지금까지의 목록을 `onPartial`로 줍니다.
    public var load: @Sendable (
        _ onPartial: @escaping @Sendable (VaultTrashListing) async -> Void
    ) async throws -> VaultTrashListing
    public var restore: @Sendable (_ items: [VaultTrashItem], _ policy: TrashRestorePolicy) async -> TrashOperationResult
    public var deletePermanently: @Sendable (_ items: [VaultTrashItem]) async -> TrashOperationResult
    public var emptyTrash: @Sendable (
        _ onProgress: @escaping @Sendable (TrashProgress) async -> Void
    ) async throws -> Void

    public init(
        isLiveDataSource: Bool = false,
        load: @escaping @Sendable (@escaping @Sendable (VaultTrashListing) async -> Void) async throws -> VaultTrashListing,
        restore: @escaping @Sendable ([VaultTrashItem], TrashRestorePolicy) async -> TrashOperationResult,
        deletePermanently: @escaping @Sendable ([VaultTrashItem]) async -> TrashOperationResult,
        emptyTrash: @escaping @Sendable (@escaping @Sendable (TrashProgress) async -> Void) async throws -> Void
    ) {
        self.isLiveDataSource = isLiveDataSource
        self.load = load
        self.restore = restore
        self.deletePermanently = deletePermanently
        self.emptyTrash = emptyTrash
    }

    /// 목 액션입니다. 네트워크 없이 화면 흐름만 검증합니다.
    public static var mock: TrashActions {
        let box = MockTrashBox(items: TrashViewModel.mockItems)
        return TrashActions(
            load: { _ in box.listing() },
            restore: { items, _ in box.remove(items) },
            deletePermanently: { items in box.remove(items) },
            emptyTrash: { _ in box.removeAll() }
        )
    }
}

private final class MockTrashBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [VaultTrashItem]

    init(items: [VaultTrashItem]) {
        self.items = items
    }

    func listing() -> VaultTrashListing {
        lock.withLock {
            VaultTrashListing(
                items: items,
                undecryptableCount: items.filter { !$0.canDecrypt }.count
            )
        }
    }

    func remove(_ targets: [VaultTrashItem]) -> TrashOperationResult {
        lock.withLock {
            let ids = Set(targets.map(\.id))
            items.removeAll { ids.contains($0.id) }
            return TrashOperationResult(succeededIDs: Array(ids))
        }
    }

    func removeAll() {
        lock.withLock { items = [] }
    }
}

/// 휴지통 화면 뷰 모델입니다. 선택 복원/삭제, 비우기 확인, 마커를 다룹니다.
@MainActor
@Observable
public final class TrashViewModel {
    /// 한 번에 목록에 넣는 줄 수입니다. 수십만 줄을 한꺼번에 넣으면 갱신할 때마다 화면이 멈춥니다.
    static let rowsPerStep = 500

    public private(set) var items: [VaultTrashItem] = []
    private var visibleRowCount = TrashViewModel.rowsPerStep
    public private(set) var undecryptableCount = 0
    public var selectedIDs: Set<String> = []
    public var restorePolicy: TrashRestorePolicy = .failOnConflict
    public private(set) var isLoading = false
    /// 이번에 읽은 휴지통 항목 수입니다. 보관함 밖 항목과 함께 지워진 항목도 셉니다.
    public private(set) var readCount = 0
    /// 마지막으로 읽을 때 일부를 불러오지 못했습니다.
    public private(set) var isIncomplete = false
    /// 휴지통을 비우는 동안의 진행 상황입니다.
    public private(set) var emptyProgress: TrashProgress?
    /// 복원·삭제·비우기를 하는 중입니다. 같은 작업이 두 번 돌지 않게 합니다.
    public private(set) var isWorking = false
    public private(set) var errorMessage: String?
    public private(set) var noticeMessage: String?
    public var showsEmptyConfirmation = false
    public var showsDeleteConfirmation = false
    /// 최근 복원 마커입니다. 삭제 마커는 삭제 시각에서 파생합니다.
    public private(set) var restoredMarkers: [TrashActivityMarker] = []

    /// 샘플(목) 데이터 화면인지 여부입니다.
    public var showsSampleDataBanner: Bool {
        !actions.isLiveDataSource
    }

    @ObservationIgnored
    private let actions: TrashActions
    @ObservationIgnored
    private let clock: any BrowserClock
    @ObservationIgnored
    private var loadTask: Task<Void, Never>?
    /// 새로 읽기 시작하면 앞서 읽던 결과는 버립니다.
    @ObservationIgnored
    private var loadID = 0
    /// 읽는 동안 되살리거나 지운 항목입니다. 늦게 온 목록에 섞여 다시 나타나지 않게 합니다.
    @ObservationIgnored
    private var handledIDs: Set<String> = []
    @ObservationIgnored
    private var hasLeft = false

    public init(
        actions: TrashActions = .mock,
        clock: any BrowserClock = SystemBrowserClock()
    ) {
        self.actions = actions
        self.clock = clock
    }

    public var selectedItems: [VaultTrashItem] {
        items.filter { selectedIDs.contains($0.id) }
    }

    public var hasSelection: Bool {
        !selectedIDs.isEmpty
    }

    /// 지금 목록에 넣을 앞부분입니다. 끝까지 내리면 `showMoreRows()`로 늘립니다.
    public var visibleItems: ArraySlice<VaultTrashItem> {
        items.prefix(visibleRowCount)
    }

    public var hasMoreRows: Bool {
        items.count > visibleRowCount
    }

    public func showMoreRows() {
        visibleRowCount += Self.rowsPerStep
    }

    public func marker(for item: VaultTrashItem) -> TrashActivityMarker? {
        let restored = restoredMarkers.first { $0.itemID == item.id }
        if let restored, restored.isRecent(now: clock.now()) {
            return restored
        }
        guard let deleted = TrashActivityMarker.recentlyDeleted(item: item) else {
            return nil
        }
        return deleted.isRecent(now: clock.now()) ? deleted : nil
    }

    /// 휴지통을 새로 읽습니다. 지난 목록은 새 목록이 올 때까지 그대로 보여 줍니다.
    public func load() async {
        loadTask?.cancel()
        loadID += 1
        let id = loadID
        hasLeft = false
        handledIDs = []
        isLoading = true
        readCount = 0
        let task = Task { await read(id) }
        loadTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// 화면을 떠나면 읽기를 멈춥니다. 읽은 목록은 남깁니다.
    public func leave() {
        hasLeft = true
        loadTask?.cancel()
    }

    private func read(_ id: Int) async {
        do {
            let listing = try await actions.load { [weak self] partial in
                await self?.show(partial, of: id)
            }
            show(listing, of: id)
            if id == loadID {
                isIncomplete = !listing.isComplete
            }
        } catch {
            if id == loadID, !Task.isCancelled {
                isIncomplete = true
                errorMessage = Self.koreanMessage(for: error)
            }
        }
        if id == loadID {
            isLoading = false
        }
    }

    private func show(_ listing: VaultTrashListing, of id: Int) {
        guard id == loadID else {
            return
        }
        readCount = listing.readCount
        // 다 읽기 전에는 지난 목록보다 많아졌을 때만 바꿔, 보던 항목이 사라지지 않게 합니다.
        guard listing.isComplete || listing.items.count > items.count else {
            return
        }
        items = handledIDs.isEmpty ? listing.items : listing.items.filter { !handledIDs.contains($0.id) }
        undecryptableCount = listing.undecryptableCount
        if listing.isComplete {
            selectedIDs.formIntersection(items.map(\.id))
        }
    }

    public func toggleSelection(_ item: VaultTrashItem) {
        if selectedIDs.contains(item.id) {
            selectedIDs.remove(item.id)
        } else {
            selectedIDs.insert(item.id)
        }
    }

    public func restoreSelected() async {
        let targets = selectedItems
        guard !targets.isEmpty, !isWorking else {
            return
        }
        isWorking = true
        defer { isWorking = false }
        let result = await actions.restore(targets, restorePolicy)
        apply(result, successVerb: "복원")
        for id in result.succeededIDs {
            restoredMarkers.append(
                TrashActivityMarker(itemID: id, kind: .restored, occurredAt: clock.now())
            )
        }
    }

    public func requestDeleteSelected() {
        guard hasSelection else {
            return
        }
        showsDeleteConfirmation = true
    }

    public func confirmDeleteSelected() async {
        showsDeleteConfirmation = false
        let targets = selectedItems
        guard !targets.isEmpty, !isWorking else {
            return
        }
        isWorking = true
        defer { isWorking = false }
        let result = await actions.deletePermanently(targets)
        apply(result, successVerb: "영구 삭제")
    }

    public func requestEmptyTrash() {
        showsEmptyConfirmation = true
    }

    public func confirmEmptyTrash() async {
        showsEmptyConfirmation = false
        guard !isWorking else {
            return
        }
        isWorking = true
        // 비우기도 목록을 처음부터 읽으므로 함께 읽지 않습니다.
        loadTask?.cancel()
        do {
            try await actions.emptyTrash { [weak self] progress in
                await self?.show(progress)
            }
            items = []
            undecryptableCount = 0
            selectedIDs = []
            isIncomplete = false
            noticeMessage = "휴지통을 비웠어요."
            errorMessage = nil
        } catch {
            noticeMessage = nil
            errorMessage = Self.koreanMessage(for: error)
        }
        emptyProgress = nil
        isWorking = false
        if !hasLeft {
            await load()
        }
    }

    private func show(_ progress: TrashProgress) {
        emptyProgress = progress
    }

    /// 로그아웃하면 이전 계정의 파일 이름을 화면에 남기지 않습니다.
    public func reset() {
        loadTask?.cancel()
        loadID += 1
        isLoading = false
        isIncomplete = false
        readCount = 0
        visibleRowCount = Self.rowsPerStep
        items = []
        undecryptableCount = 0
        selectedIDs = []
        restoredMarkers = []
        noticeMessage = nil
        errorMessage = nil
    }

    public func dismissError() {
        errorMessage = nil
    }

    private func apply(_ result: TrashOperationResult, successVerb: String) {
        if result.failures.isEmpty {
            noticeMessage = "\(result.succeededIDs.count)개 항목을 \(successVerb)했어요."
            errorMessage = nil
        } else if result.succeededIDs.isEmpty {
            errorMessage = result.failures.first?.message
            noticeMessage = nil
        } else {
            noticeMessage = "\(result.succeededIDs.count)개 항목을 \(successVerb)했어요."
            errorMessage = "\(result.failures.count)개 항목은 처리하지 못했어요. "
                + (result.failures.first?.message ?? "")
        }
        // 목록 전체를 다시 읽으면 오래 걸리므로 끝난 항목만 뺍니다.
        let succeededIDs = Set(result.succeededIDs)
        handledIDs.formUnion(succeededIDs)
        items.removeAll { succeededIDs.contains($0.id) }
        undecryptableCount = items.count { !$0.canDecrypt }
        selectedIDs.subtract(succeededIDs)
    }

    private static func koreanMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError, let message = localized.errorDescription {
            return message
        }
        return "휴지통을 불러오지 못했어요. 잠시 후 다시 시도해 주세요."
    }
}

public extension TrashViewModel {
    /// 미리보기/목 화면용 항목입니다. 암호화 이름은 더미 값입니다.
    nonisolated static var mockItems: [VaultTrashItem] {
        let now = Date()
        return [
            VaultTrashItem(
                id: "mock-trash-photo",
                decryptedName: "여행 사진.jpg",
                originalPath: "/사진/여행 사진.jpg",
                isDirectory: false,
                size: 2_400_000,
                trashedAt: now.addingTimeInterval(-3_600),
                parentID: "mock-photo-folder",
                encryptedName: "mock-encrypted-photo"
            ),
            VaultTrashItem(
                id: "mock-trash-memo",
                decryptedName: "메모.txt",
                originalPath: "/메모.txt",
                isDirectory: false,
                size: 1_200,
                trashedAt: now.addingTimeInterval(-3 * 24 * 3_600),
                parentID: "mock-root",
                encryptedName: "mock-encrypted-memo"
            ),
            VaultTrashItem(
                id: "mock-trash-unknown",
                decryptedName: nil,
                originalPath: nil,
                isDirectory: false,
                size: 512,
                trashedAt: now.addingTimeInterval(-2 * 3_600),
                parentID: "mock-root",
                encryptedName: "mock-encrypted-unknown"
            ),
        ]
    }
}
