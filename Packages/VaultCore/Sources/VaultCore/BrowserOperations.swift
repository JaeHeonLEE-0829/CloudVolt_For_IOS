import Foundation

/// 이동/복사 충돌 정책입니다. 기존 항목을 조용히 덮어쓰지 않습니다.
public enum MoveConflictPolicy: String, CaseIterable, Codable, Equatable, Sendable {
    /// `이름 (1).ext`처럼 새 이름을 붙여 둘 다 유지합니다.
    case keepBoth
    /// 폴더끼리 병합합니다. 파일 충돌은 둘 다 유지로 떨어집니다.
    case merge

    public var koreanTitle: String {
        switch self {
        case .keepBoth: "둘 다 유지"
        case .merge: "폴더 병합"
        }
    }
}

/// 이동 계획 한 건입니다.
public struct MovePlanEntry: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// 충돌 없이 원래 이름으로 이동합니다.
        case move(destinationName: String)
        /// 새 이름으로 이동합니다.
        case rename(destinationName: String)
        /// 같은 이름 폴더와 병합합니다.
        case mergeIntoFolder(destinationName: String)
    }

    public var itemID: String
    public var sourceName: String
    public var isDirectory: Bool
    public var action: Action

    public init(itemID: String, sourceName: String, isDirectory: Bool, action: Action) {
        self.itemID = itemID
        self.sourceName = sourceName
        self.isDirectory = isDirectory
        self.action = action
    }

    public var destinationName: String {
        switch action {
        case let .move(name), let .rename(name), let .mergeIntoFolder(name):
            name
        }
    }

    public var isConflict: Bool {
        switch action {
        case .move:
            false
        case .rename, .mergeIntoFolder:
            true
        }
    }
}

/// 이동/병합 충돌 계획 순수 로직입니다.
public enum MoveConflictPlanner {
    /// `이름 (1).ext` 규칙으로 겹치지 않는 이름을 만듭니다.
    public static func uniqueName(for name: String, existingNames: [String]) -> String {
        let existingKeys = Set(existingNames.map(VaultNameValidator.nameKey))
        let normalized = VaultNameValidator.nameKey(name) == name.lowercased()
            ? name
            : name.precomposedStringWithCanonicalMapping
        guard existingKeys.contains(VaultNameValidator.nameKey(normalized)) else {
            return normalized
        }
        let nsName = normalized as NSString
        let ext = nsName.pathExtension
        let stem = ext.isEmpty ? normalized : nsName.deletingPathExtension
        var counter = 1
        while true {
            let candidate = ext.isEmpty
                ? "\(stem) (\(counter))"
                : "\(stem) (\(counter)).\(ext)"
            if !existingKeys.contains(VaultNameValidator.nameKey(candidate)) {
                return candidate
            }
            counter += 1
        }
    }

    /// 대상 폴더의 기존 항목과 대조해 이동 계획을 세웁니다.
    ///
    /// 계획에 포함된 이름끼리도 서로 겹치지 않게 예약합니다.
    public static func plan(
        moving items: [VaultBrowserItem],
        into destinationItems: [VaultBrowserItem],
        policy: MoveConflictPolicy
    ) -> [MovePlanEntry] {
        var reservedNames = destinationItems.map(\.name)
        let destinationByKey = Dictionary(
            destinationItems.map { ($0.nameKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return items.map { item in
            let conflict = destinationByKey[item.nameKey]
            let entry: MovePlanEntry
            if let conflict {
                if policy == .merge, item.isDirectory, conflict.isDirectory {
                    entry = MovePlanEntry(
                        itemID: item.id,
                        sourceName: item.name,
                        isDirectory: item.isDirectory,
                        action: .mergeIntoFolder(destinationName: conflict.name)
                    )
                } else {
                    let newName = uniqueName(for: item.name, existingNames: reservedNames)
                    entry = MovePlanEntry(
                        itemID: item.id,
                        sourceName: item.name,
                        isDirectory: item.isDirectory,
                        action: .rename(destinationName: newName)
                    )
                    reservedNames.append(newName)
                }
            } else {
                entry = MovePlanEntry(
                    itemID: item.id,
                    sourceName: item.name,
                    isDirectory: item.isDirectory,
                    action: .move(destinationName: item.name)
                )
                reservedNames.append(item.name)
            }
            return entry
        }
    }
}

/// 삭제 유예 시간입니다. (PRD 5.2: 5/10/20/30초, 기본 10초)
public enum DeleteUndoDuration: Int, CaseIterable, Codable, Equatable, Sendable {
    case fiveSeconds = 5
    case tenSeconds = 10
    case twentySeconds = 20
    case thirtySeconds = 30

    public static let `default` = DeleteUndoDuration.tenSeconds

    public var seconds: TimeInterval {
        TimeInterval(rawValue)
    }

    public var koreanTitle: String {
        "\(rawValue)초"
    }
}

/// 유예 중인 삭제 한 건입니다. 만료 전에는 실제 Drive 삭제를 하지 않습니다.
public struct PendingDeletion: Equatable, Identifiable, Sendable {
    public var id: String
    public var items: [VaultBrowserItem]
    public var requestedAt: Date
    public var expiresAt: Date

    public init(id: String, items: [VaultBrowserItem], requestedAt: Date, expiresAt: Date) {
        self.id = id
        self.items = items
        self.requestedAt = requestedAt
        self.expiresAt = expiresAt
    }

    public func remainingSeconds(now: Date) -> TimeInterval {
        max(0, expiresAt.timeIntervalSince(now))
    }

    public func isExpired(now: Date) -> Bool {
        now >= expiresAt
    }
}

/// 주입 가능한 시계입니다. 테스트에서 시간을 직접 전진시킵니다.
public protocol BrowserClock: Sendable {
    func now() -> Date
}

public struct SystemBrowserClock: BrowserClock {
    public init() {}

    public func now() -> Date {
        Date()
    }
}

/// 삭제 유예(Undo) 관리자입니다. 실제 삭제 실행은 호출자가 만료 목록으로 수행합니다.
public struct PendingDeletionManager: Equatable, Sendable {
    public private(set) var pending: [PendingDeletion]

    public init(pending: [PendingDeletion] = []) {
        self.pending = pending
    }

    /// 유예 중인 항목 식별자 집합입니다. 목록에서 숨길 때 씁니다.
    public var pendingItemIDs: Set<String> {
        Set(pending.flatMap { $0.items.map(\.id) })
    }

    @discardableResult
    public mutating func schedule(
        items: [VaultBrowserItem],
        duration: DeleteUndoDuration = .default,
        now: Date,
        id: String = UUID().uuidString
    ) -> PendingDeletion {
        let deletion = PendingDeletion(
            id: id,
            items: items,
            requestedAt: now,
            expiresAt: now.addingTimeInterval(duration.seconds)
        )
        pending.append(deletion)
        return deletion
    }

    /// 실행 취소합니다. 취소된 삭제 건을 돌려주고, 없으면 `nil`입니다.
    @discardableResult
    public mutating func undo(id: String) -> PendingDeletion? {
        guard let index = pending.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        return pending.remove(at: index)
    }

    /// 만료된 삭제 건을 꺼냅니다. 호출자는 이 항목들을 실제로 휴지통으로 보냅니다.
    public mutating func collectExpired(now: Date) -> [PendingDeletion] {
        let expired = pending.filter { $0.isExpired(now: now) }
        pending.removeAll { $0.isExpired(now: now) }
        return expired
    }
}

/// 네비게이션 히스토리 한 칸입니다. 스크롤·선택 복원 상태를 함께 보관합니다.
public struct NavigationHistoryEntry: Equatable, Sendable {
    public var path: String
    /// 스크롤 위치 복원용 앵커 항목 식별자입니다.
    public var scrollAnchorItemID: String?
    public var selectedItemIDs: Set<String>

    public init(path: String, scrollAnchorItemID: String? = nil, selectedItemIDs: Set<String> = []) {
        self.path = VaultPath.normalized(path)
        self.scrollAnchorItemID = scrollAnchorItemID
        self.selectedItemIDs = selectedItemIDs
    }
}

/// 뒤로/앞으로/상위/홈 히스토리입니다.
public struct BrowserNavigationHistory: Equatable, Sendable {
    public private(set) var entries: [NavigationHistoryEntry]
    public private(set) var currentIndex: Int
    /// 즐겨찾기에서 폴더를 열었을 때 그 폴더가 놓인 칸입니다.
    /// 이 칸에서는 뒤로 가면 보관함의 이전 위치가 아니라 즐겨찾기 화면으로 돌아갑니다.
    public private(set) var favoritesEntryIndex: Int?

    public init(rootPath: String = VaultPath.root) {
        entries = [NavigationHistoryEntry(path: rootPath)]
        currentIndex = 0
    }

    public var current: NavigationHistoryEntry {
        entries[currentIndex]
    }

    public var currentPath: String {
        current.path
    }

    public var canGoBack: Bool {
        currentIndex > 0
    }

    public var canGoForward: Bool {
        currentIndex < entries.count - 1
    }

    public var canGoUp: Bool {
        currentPath != VaultPath.root
    }

    /// 지금 칸이 즐겨찾기에서 연 폴더인지 여부입니다.
    public var isAtFavoritesEntry: Bool {
        favoritesEntryIndex == currentIndex
    }

    /// 지금 칸을 즐겨찾기에서 연 폴더로 표시합니다.
    public mutating func markFavoritesEntry() {
        favoritesEntryIndex = currentIndex
    }

    /// 즐겨찾기에서 연 폴더 표시를 지웁니다.
    public mutating func clearFavoritesEntry() {
        favoritesEntryIndex = nil
    }

    /// 현재 칸의 스크롤·선택 상태를 갱신합니다. 떠나기 전에 호출하세요.
    public mutating func updateCurrent(scrollAnchorItemID: String?, selectedItemIDs: Set<String>) {
        entries[currentIndex].scrollAnchorItemID = scrollAnchorItemID
        entries[currentIndex].selectedItemIDs = selectedItemIDs
    }

    /// 새 경로로 이동합니다. 앞으로 히스토리는 버립니다.
    public mutating func navigate(to path: String) {
        let normalized = VaultPath.normalized(path)
        guard normalized != currentPath else {
            return
        }
        entries.removeSubrange((currentIndex + 1)...)
        entries.append(NavigationHistoryEntry(path: normalized))
        currentIndex = entries.count - 1
        if let favoritesEntryIndex, favoritesEntryIndex > currentIndex {
            self.favoritesEntryIndex = nil
        }
    }

    @discardableResult
    public mutating func goBack() -> NavigationHistoryEntry? {
        guard canGoBack else {
            return nil
        }
        currentIndex -= 1
        return current
    }

    @discardableResult
    public mutating func goForward() -> NavigationHistoryEntry? {
        guard canGoForward else {
            return nil
        }
        currentIndex += 1
        return current
    }

    public mutating func goUp() {
        navigate(to: VaultPath.parent(of: currentPath))
    }

    public mutating func goHome() {
        navigate(to: VaultPath.root)
    }
}

/// 선택 항목 속성 집계입니다. (PRD 5.2 속성 시트)
public struct BrowserSelectionSummary: Equatable, Sendable {
    /// 사용자가 직접 고른 항목 수입니다. 하위 항목은 포함하지 않습니다.
    public var selectedItemCount: Int
    /// 하위 포함 총 파일 수입니다.
    public var fileCount: Int
    /// 하위 포함 총 폴더 수입니다.
    public var folderCount: Int
    /// 하위 포함 총 바이트입니다.
    public var totalBytes: Int64
    public var kindCounts: [VaultFileKind: Int]
    /// 색인 기준 시각입니다. 색인이 없으면 `nil`입니다.
    public var indexAsOf: Date?

    public init(
        selectedItemCount: Int = 0,
        fileCount: Int,
        folderCount: Int,
        totalBytes: Int64,
        kindCounts: [VaultFileKind: Int],
        indexAsOf: Date?
    ) {
        self.selectedItemCount = selectedItemCount
        self.fileCount = fileCount
        self.folderCount = folderCount
        self.totalBytes = totalBytes
        self.kindCounts = kindCounts
        self.indexAsOf = indexAsOf
    }

    /// 종류별 분포를 많은 순(동률이면 한국어 이름순)으로 돌려줍니다.
    public var kindDistribution: [(kind: VaultFileKind, count: Int)] {
        kindCounts
            .map { (kind: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count {
                    return lhs.count > rhs.count
                }
                return lhs.kind.koreanTitle < rhs.kind.koreanTitle
            }
    }

    /// 선택 항목과 (알려진) 하위 항목을 한 번에 집계합니다.
    ///
    /// 부모 폴더와 그 하위 항목을 함께 선택해도 같은 항목을 두 번
    /// 세지 않도록 식별자 기준으로 중복을 제거합니다.
    public static func summarize(
        selected: [VaultBrowserItem],
        descendants: [VaultBrowserItem] = [],
        indexAsOf: Date? = nil
    ) -> BrowserSelectionSummary {
        var seenIDs = Set<String>()
        var all: [VaultBrowserItem] = []
        for item in selected + descendants where seenIDs.insert(item.id).inserted {
            all.append(item)
        }
        var kindCounts: [VaultFileKind: Int] = [:]
        for item in all {
            kindCounts[item.kind, default: 0] += 1
        }
        return BrowserSelectionSummary(
            selectedItemCount: Set(selected.map(\.id)).count,
            fileCount: all.filter { !$0.isDirectory }.count,
            folderCount: all.filter(\.isDirectory).count,
            totalBytes: all.filter { !$0.isDirectory }.reduce(0) { $0 + max(0, $1.size) },
            kindCounts: kindCounts,
            indexAsOf: indexAsOf
        )
    }
}
