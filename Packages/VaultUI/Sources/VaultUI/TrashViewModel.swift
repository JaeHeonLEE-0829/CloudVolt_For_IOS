import Foundation
import Observation
import VaultCore

/// 휴지통 작업 경계입니다. 기본값은 목 데이터, 실연동은 휴지통 엔진을 씁니다.
public struct TrashActions: Sendable {
    /// 실제 Drive 휴지통에 연결된 액션인지 여부입니다.
    /// `false`이면 화면은 샘플 데이터 배너를 표시합니다.
    public var isLiveDataSource: Bool
    public var load: @Sendable () async throws -> VaultTrashListing
    public var restore: @Sendable (_ items: [VaultTrashItem], _ policy: TrashRestorePolicy) async -> TrashOperationResult
    public var deletePermanently: @Sendable (_ items: [VaultTrashItem]) async -> TrashOperationResult
    public var emptyTrash: @Sendable () async throws -> Void

    public init(
        isLiveDataSource: Bool = false,
        load: @escaping @Sendable () async throws -> VaultTrashListing,
        restore: @escaping @Sendable ([VaultTrashItem], TrashRestorePolicy) async -> TrashOperationResult,
        deletePermanently: @escaping @Sendable ([VaultTrashItem]) async -> TrashOperationResult,
        emptyTrash: @escaping @Sendable () async throws -> Void
    ) {
        self.isLiveDataSource = isLiveDataSource
        self.load = load
        self.restore = restore
        self.deletePermanently = deletePermanently
        self.emptyTrash = emptyTrash
    }

    /// 실제 Drive 휴지통 엔진 액션입니다.
    public static func live(engine: VaultTrashEngine) -> TrashActions {
        TrashActions(
            isLiveDataSource: true,
            load: { try await engine.loadListing() },
            restore: { items, policy in await engine.restore(items: items, policy: policy) },
            deletePermanently: { items in await engine.deletePermanently(items: items) },
            emptyTrash: { try await engine.emptyTrash() }
        )
    }

    /// 목 액션입니다. 네트워크 없이 화면 흐름만 검증합니다.
    public static var mock: TrashActions {
        let box = MockTrashBox(items: TrashViewModel.mockItems)
        return TrashActions(
            load: { box.listing() },
            restore: { items, _ in box.remove(items) },
            deletePermanently: { items in box.remove(items) },
            emptyTrash: { box.removeAll() }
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
                totalCount: items.count,
                isTruncated: false,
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
    public private(set) var items: [VaultTrashItem] = []
    public private(set) var totalCount = 0
    public private(set) var isTruncated = false
    public private(set) var undecryptableCount = 0
    public var selectedIDs: Set<String> = []
    public var restorePolicy: TrashRestorePolicy = .failOnConflict
    public private(set) var isLoading = false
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
        !selectedItems.isEmpty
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

    public func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let listing = try await actions.load()
            items = listing.items
            totalCount = listing.totalCount
            isTruncated = listing.isTruncated
            undecryptableCount = listing.undecryptableCount
            selectedIDs = selectedIDs.intersection(Set(items.map(\.id)))
        } catch {
            errorMessage = Self.koreanMessage(for: error)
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
        await load()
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
        await load()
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
        defer { isWorking = false }
        do {
            try await actions.emptyTrash()
            noticeMessage = "휴지통을 비웠어요."
            errorMessage = nil
        } catch {
            noticeMessage = nil
            errorMessage = Self.koreanMessage(for: error)
        }
        await load()
    }

    /// 로그아웃하면 이전 계정의 파일 이름을 화면에 남기지 않습니다.
    public func reset() {
        items = []
        totalCount = 0
        isTruncated = false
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
        selectedIDs.subtract(result.succeededIDs)
    }

    private static func koreanMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError, let message = localized.errorDescription {
            return message
        }
        return "휴지통을 불러오지 못했어요. 잠시 후 다시 시도해 주세요."
    }

    /// 미리보기/목 화면용 항목입니다. 암호화 이름은 더미 값입니다.
    public nonisolated static var mockItems: [VaultTrashItem] {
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
