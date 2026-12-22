import Foundation
import Observation
import VaultCore

/// 검색 작업 경계입니다. 기본값은 목 데이터, 실연동은 이름 색인을 씁니다.
public struct SearchActions: Sendable {
    /// 실제 보관함 이름 색인에 연결된 액션인지 여부입니다.
    /// `false`이면 화면은 샘플 데이터 배너를 표시합니다.
    public var isLiveDataSource: Bool
    public var search: @Sendable (_ query: String, _ scope: VaultSearchScope) async throws -> [VaultSearchResult]
    public var indexStatus: @Sendable () async -> NameIndexStatus
    public var rebuildIndex: @Sendable () async throws -> Void
    /// 색인을 최신으로 맞춥니다. 처음이면 만들고, 그 뒤에는 바뀐 것만 받습니다.
    public var syncIndex: @Sendable () async -> Void = {}

    public init(
        isLiveDataSource: Bool = false,
        search: @escaping @Sendable (String, VaultSearchScope) async throws -> [VaultSearchResult],
        indexStatus: @escaping @Sendable () async -> NameIndexStatus,
        rebuildIndex: @escaping @Sendable () async throws -> Void
    ) {
        self.isLiveDataSource = isLiveDataSource
        self.search = search
        self.indexStatus = indexStatus
        self.rebuildIndex = rebuildIndex
    }

    /// 목 액션입니다. 탐색기 목 항목을 인메모리로 검색합니다.
    public static func mock(items: [VaultBrowserItem] = BrowserViewModel.mockItems) -> SearchActions {
        SearchActions(
            search: { query, scope in
                items.compactMap { item in
                    guard scope.contains(itemPath: item.path),
                          let offset = SearchTextTokenizer.matchOffset(name: item.name, query: query)
                    else {
                        return nil
                    }
                    return VaultSearchResult(item: item, matchOffset: offset)
                }
                .sorted { $0.matchOffset < $1.matchOffset }
            },
            indexStatus: { .ready },
            rebuildIndex: {}
        )
    }

    /// 실제 로컬 FTS5 색인 액션입니다.
    public static func live(
        index: VaultNameIndex,
        synchronizer: VaultIndexSynchronizer
    ) -> SearchActions {
        var actions = SearchActions(
            isLiveDataSource: true,
            search: { query, scope in
                try await index.search(query: query, scope: scope)
            },
            indexStatus: {
                await index.status
            },
            rebuildIndex: {
                // 만들다 멈췄으면 모은 곳부터 잇고, 색인이 실패 상태면 저절로 처음부터 만듭니다.
                try await synchronizer.sync()
            }
        )
        actions.syncIndex = { try? await synchronizer.sync() }
        return actions
    }
}

/// 검색 화면 뷰 모델입니다. 범위 칩, 최근 검색어, 결과, 폴더 점프를 다룹니다.
@MainActor
@Observable
public final class SearchViewModel {
    public var query: String = ""
    public var scope: VaultSearchScope = .entireVault
    /// 범위 칩에 표시할 현재 폴더 경로입니다.
    public var currentFolderPath: String = VaultPath.root {
        didSet {
            // 칩에 없는 옛 폴더로 검색 범위가 묶여 있지 않게 합니다.
            if !scopeOptions.contains(scope) {
                scope = .entireVault
            }
        }
    }

    public private(set) var results: [VaultSearchResult] = []
    public private(set) var recentQueries: [String] = []
    public private(set) var recentSearchEnabled = true
    public private(set) var indexStatus: NameIndexStatus = .none
    public private(set) var isSearching = false
    public private(set) var errorMessage: String?
    /// 사용자가 고른 점프 대상입니다. 루트 뷰가 탐색기에 반영합니다.
    public private(set) var pendingJump: SearchJumpTarget?

    /// 샘플(목) 데이터 화면인지 여부입니다.
    public var showsSampleDataBanner: Bool {
        !actions.isLiveDataSource
    }

    @ObservationIgnored
    private let actions: SearchActions
    @ObservationIgnored
    private let recentStore: RecentSearchStore
    @ObservationIgnored
    private var isSyncingIndex = false

    public init(
        currentFolderPath initialFolderPath: String = VaultPath.root,
        actions: SearchActions = .mock(),
        recentStore: RecentSearchStore = RecentSearchStore(fileURL: nil)
    ) {
        currentFolderPath = VaultPath.normalized(initialFolderPath)
        self.actions = actions
        self.recentStore = recentStore
    }

    public var scopeOptions: [VaultSearchScope] {
        if currentFolderPath == VaultPath.root {
            return [.entireVault]
        }
        return [.folder(path: currentFolderPath), .entireVault]
    }

    public func load() async {
        indexStatus = await actions.indexStatus()
        recentQueries = await recentStore.queries
        recentSearchEnabled = await recentStore.isEnabled
        let wasReady = indexStatus == .ready
        isSyncingIndex = true
        let sync = Task { [weak self, actions] in
            await actions.syncIndex()
            self?.isSyncingIndex = false
        }
        // 처음 만드는 동안에도 상태가 바뀌면 화면에 반영합니다. 화면을 닫으면 멈춥니다.
        while isSyncingIndex, indexStatus != .ready, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            indexStatus = await actions.indexStatus()
        }
        await sync.value
        // 맞추기가 끝났는데 준비되지 않았으면 실패한 것입니다. 만드는 중으로 두면 다시 시도할 수 없습니다.
        indexStatus = await actions.indexStatus() == .ready ? .ready : .failed
        // 색인을 만드는 동안 찾은 결과는 일부뿐이므로 다시 찾습니다.
        if !wasReady, indexStatus == .ready, !Task.isCancelled {
            await search(recordRecent: false)
        }
    }

    /// 로그아웃하면 이전 계정의 검색어와 파일 이름을 남기지 않습니다.
    public func reset() async {
        query = ""
        results = []
        scope = .entireVault
        errorMessage = nil
        await clearRecentQueries()
    }

    public func selectScope(_ newScope: VaultSearchScope) async {
        scope = newScope
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            await search(recordRecent: false)
        }
    }

    /// 입력이 잠시 멈추면 검색합니다. 최근 검색어에는 남기지 않습니다.
    public func searchAsTyped() async {
        isSearching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else {
            return
        }
        await search(recordRecent: false)
    }

    public func recordQuery() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        try? await recentStore.record(trimmed)
        recentQueries = await recentStore.queries
    }

    public func search(recordRecent: Bool = true) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            return
        }
        isSearching = true
        defer { isSearching = false }
        do {
            let found = try await actions.search(trimmed, scope)
            // 찾는 사이 검색어가 바뀌었으면 늦게 온 결과를 버립니다.
            guard trimmed == query.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return
            }
            results = found
            errorMessage = nil
            if recordRecent {
                try await recentStore.record(trimmed)
                recentQueries = await recentStore.queries
            }
        } catch {
            results = []
            errorMessage = Self.koreanMessage(for: error)
        }
    }

    public func useRecentQuery(_ recent: String) async {
        query = recent
        await search()
    }

    public func deleteRecentQuery(_ recent: String) async {
        try? await recentStore.remove(query: recent)
        recentQueries = await recentStore.queries
    }

    public func clearRecentQueries() async {
        try? await recentStore.removeAll()
        recentQueries = await recentStore.queries
    }

    public func setRecentSearchEnabled(_ enabled: Bool) async {
        try? await recentStore.setEnabled(enabled)
        recentSearchEnabled = await recentStore.isEnabled
        recentQueries = await recentStore.queries
    }

    public func rebuildIndex() async {
        indexStatus = .building
        do {
            try await actions.rebuildIndex()
            indexStatus = await actions.indexStatus()
            errorMessage = nil
        } catch {
            indexStatus = .failed
            errorMessage = Self.koreanMessage(for: error)
        }
    }

    /// 결과 선택 시 원본 폴더 점프 대상을 확정합니다.
    public func jump(to result: VaultSearchResult) {
        pendingJump = result.jumpTarget
    }

    public func consumeJump() -> SearchJumpTarget? {
        defer { pendingJump = nil }
        return pendingJump
    }

    public func dismissError() {
        errorMessage = nil
    }

    private static func koreanMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError, let message = localized.errorDescription {
            return message
        }
        return "검색 중 문제가 생겼어요. 잠시 후 다시 시도해 주세요."
    }
}
