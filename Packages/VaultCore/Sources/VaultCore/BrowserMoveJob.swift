// swiftlint:disable opening_brace
import Foundation

/// 대량 이동/복사 작업 종류입니다. (PRD 5.2 `VaultJob`)
public enum VaultJobOperation: String, CaseIterable, Codable, Equatable, Sendable {
    case move
    case copy

    public var koreanTitle: String {
        switch self {
        case .move: "이동"
        case .copy: "복사"
        }
    }
}

/// `VaultJob` 전체 상태입니다.
///
/// 전이 규칙: `ready → running ⇄ paused → completed/failed`,
/// 어느 활성 상태에서든 `cancelled`로 갈 수 있습니다. `paused`에서
/// 재개하면 남은 항목부터 이어서 처리합니다. 완료·취소된 작업은
/// 다시 시작할 수 없습니다.
public enum VaultJobState: String, Codable, Equatable, Sendable {
    case ready
    case running
    case paused
    case completed
    case failed
    case cancelled

    public var koreanTitle: String {
        switch self {
        case .ready: "대기 중"
        case .running: "진행 중"
        case .paused: "멈춤"
        case .completed: "완료"
        case .failed: "실패"
        case .cancelled: "취소됨"
        }
    }

    /// 아직 끝나지 않아 멈추기/취소가 의미 있는 상태입니다.
    public var isActive: Bool {
        switch self {
        case .ready, .running, .paused:
            true
        case .completed, .failed, .cancelled:
            false
        }
    }
}

/// 작업 항목 하나의 상태입니다.
public enum VaultJobEntryStatus: String, Codable, Equatable, Sendable {
    case pending
    case running
    case done
    case failed
    case skipped

    public var koreanTitle: String {
        switch self {
        case .pending: "대기"
        case .running: "처리 중"
        case .done: "완료"
        case .failed: "실패"
        case .skipped: "건너뜀"
        }
    }
}

/// 작업 항목 한 건입니다. 원본 스냅샷과 충돌 계획 결과를 함께 보관해
/// 앱을 다시 열어도 남은 항목을 그대로 재개할 수 있습니다.
public struct VaultJobEntry: Codable, Equatable, Identifiable, Sendable {
    public var item: VaultBrowserItem
    /// 충돌 정책이 적용된 대상 이름입니다. (`이름 (1).ext` 등)
    public var destinationName: String
    /// 같은 이름 폴더와 병합하는 항목인지 여부입니다.
    public var mergesIntoFolder: Bool
    public var status: VaultJobEntryStatus
    /// 사용자에게 보여줄 수 있는 한국어 실패 사유입니다. 식별자·토큰 금지.
    public var failureMessage: String?

    public var id: String {
        item.id
    }

    public init(
        item: VaultBrowserItem,
        destinationName: String,
        mergesIntoFolder: Bool = false,
        status: VaultJobEntryStatus = .pending,
        failureMessage: String? = nil
    ) {
        self.item = item
        self.destinationName = destinationName
        self.mergesIntoFolder = mergesIntoFolder
        self.status = status
        self.failureMessage = failureMessage
    }
}

/// 대량 이동/복사 작업(`VaultJob`) 상태 머신입니다.
///
/// 실제 Drive 호출은 호출자(뷰 모델/어댑터)가 항목 단위로 수행하고,
/// 이 타입은 진행률·중단·재개·취소 전이만 책임지는 순수 로직입니다.
/// 충돌 정책은 `MoveConflictPlanner`가 세운 계획을 그대로 따르므로
/// 기존 항목을 조용히 덮어쓰는 경로는 없습니다.
public struct VaultJob: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var operation: VaultJobOperation
    public var destinationPath: String
    public var policy: MoveConflictPolicy
    public private(set) var state: VaultJobState
    public private(set) var entries: [VaultJobEntry]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        operation: VaultJobOperation,
        destinationPath: String,
        policy: MoveConflictPolicy,
        entries: [VaultJobEntry],
        state: VaultJobState = .ready,
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.operation = operation
        self.destinationPath = VaultPath.normalized(destinationPath)
        self.policy = policy
        self.entries = entries
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// 충돌 계획으로 작업을 만듭니다.
    public static func make(
        operation: VaultJobOperation,
        items: [VaultBrowserItem],
        destinationPath: String,
        destinationItems: [VaultBrowserItem],
        policy: MoveConflictPolicy,
        now: Date = Date()
    ) -> VaultJob {
        let plan = MoveConflictPlanner.plan(
            moving: items,
            into: destinationItems,
            policy: policy
        )
        let itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = plan.compactMap { entry -> VaultJobEntry? in
            guard let item = itemsByID[entry.itemID] else {
                return nil
            }
            var merges = false
            if case .mergeIntoFolder = entry.action {
                merges = true
            }
            return VaultJobEntry(
                item: item,
                destinationName: entry.destinationName,
                mergesIntoFolder: merges
            )
        }
        return VaultJob(
            operation: operation,
            destinationPath: destinationPath,
            policy: policy,
            entries: entries,
            createdAt: now
        )
    }

    // MARK: - 진행률

    public var totalCount: Int {
        entries.count
    }

    public var doneCount: Int {
        entries.count { $0.status == .done }
    }

    public var failedCount: Int {
        entries.count { $0.status == .failed }
    }

    public var remainingCount: Int {
        entries.count { $0.status == .pending || $0.status == .running }
    }

    /// 0~1 진행률입니다. 항목이 없으면 완료로 봅니다.
    public var progress: Double {
        guard totalCount > 0 else {
            return 1
        }
        let finished = entries.count {
            $0.status == .done || $0.status == .failed || $0.status == .skipped
        }
        return Double(finished) / Double(totalCount)
    }

    /// 지금 처리 중인 항목입니다.
    public var currentEntry: VaultJobEntry? {
        entries.first { $0.status == .running }
    }

    /// 다음에 처리할 대기 항목입니다.
    public var nextPendingEntry: VaultJobEntry? {
        entries.first { $0.status == .pending }
    }

    public var canPause: Bool {
        state == .running
    }

    public var canResume: Bool {
        state == .paused || state == .ready
    }

    public var canCancel: Bool {
        state.isActive
    }

    // MARK: - 상태 전이

    /// 작업을 시작하거나 재개합니다. 이미 끝난 작업은 `false`입니다.
    @discardableResult
    public mutating func start(now: Date = Date()) -> Bool {
        guard canResume else {
            return false
        }
        state = .running
        updatedAt = now
        return true
    }

    /// `[멈추기]`입니다. 처리 중인 항목은 대기로 되돌려 재개 시 다시
    /// 시도하게 합니다(부분 적용된 항목을 완료로 오인하지 않기 위함).
    @discardableResult
    public mutating func pause(now: Date = Date()) -> Bool {
        guard state == .running else {
            return false
        }
        for index in entries.indices where entries[index].status == .running {
            entries[index].status = .pending
        }
        state = .paused
        updatedAt = now
        return true
    }

    /// 남은 항목을 모두 건너뛰고 작업을 취소합니다.
    @discardableResult
    public mutating func cancel(now: Date = Date()) -> Bool {
        guard canCancel else {
            return false
        }
        for index in entries.indices
            where entries[index].status == .pending || entries[index].status == .running
        {
            entries[index].status = .skipped
        }
        state = .cancelled
        updatedAt = now
        return true
    }

    /// 다음 대기 항목을 처리 중으로 표시하고 돌려줍니다.
    /// 멈춤/취소 상태에서는 `nil`이라 실행 루프가 자연히 멈춥니다.
    public mutating func beginNextEntry(now: Date = Date()) -> VaultJobEntry? {
        guard state == .running,
              let index = entries.firstIndex(where: { $0.status == .pending })
        else {
            return nil
        }
        entries[index].status = .running
        entries[index].failureMessage = nil
        updatedAt = now
        return entries[index]
    }

    /// 항목 성공을 기록합니다. 마지막 항목이면 작업도 종료 상태가 됩니다.
    public mutating func markDone(itemID: String, now: Date = Date()) {
        updateEntry(itemID: itemID, now: now) { entry in
            entry.status = .done
            entry.failureMessage = nil
        }
    }

    /// 항목 실패를 기록합니다. 나머지 항목은 계속 처리할 수 있습니다.
    public mutating func markFailed(itemID: String, message: String, now: Date = Date()) {
        updateEntry(itemID: itemID, now: now) { entry in
            entry.status = .failed
            entry.failureMessage = message
        }
    }

    /// 실패한 항목만 다시 대기 상태로 돌려 재시도할 수 있게 합니다.
    @discardableResult
    public mutating func retryFailed(now: Date = Date()) -> Bool {
        guard state == .failed || state == .completed || state == .paused else {
            return false
        }
        var retried = false
        for index in entries.indices where entries[index].status == .failed {
            entries[index].status = .pending
            entries[index].failureMessage = nil
            retried = true
        }
        guard retried else {
            return false
        }
        state = .paused
        updatedAt = now
        return true
    }

    private mutating func updateEntry(
        itemID: String,
        now: Date,
        mutate: (inout VaultJobEntry) -> Void
    ) {
        guard let index = entries.firstIndex(where: { $0.id == itemID }) else {
            return
        }
        mutate(&entries[index])
        updatedAt = now
        finishIfNeeded()
    }

    private mutating func finishIfNeeded() {
        guard state == .running || state == .paused, remainingCount == 0 else {
            return
        }
        state = failedCount > 0 ? .failed : .completed
    }
}

/// 항목별 최근 다운로드 위치 기록입니다. 기기 로컬 메타데이터로만
/// 보관하며 Google Drive에는 올리지 않습니다.
public struct RecentDownloadRecord: Codable, Equatable, Identifiable, Sendable {
    public var itemID: String
    /// 사용자에게 보여줄 위치 표시입니다. (예: `파일 앱 > 다운로드`)
    public var locationDisplay: String
    /// 바로 열기에 쓸 로컬 경로입니다. 어댑터가 북마크 등으로 해석합니다.
    /// 없으면 표시만 하고 열기 버튼을 숨깁니다.
    public var localPath: String?
    public var downloadedAt: Date

    public var id: String {
        itemID
    }

    public init(
        itemID: String,
        locationDisplay: String,
        localPath: String? = nil,
        downloadedAt: Date = Date()
    ) {
        self.itemID = itemID
        self.locationDisplay = locationDisplay
        self.localPath = localPath
        self.downloadedAt = downloadedAt
    }

    /// 바로 열 수 있는 기록인지 여부입니다.
    public var canOpen: Bool {
        guard let localPath else {
            return false
        }
        return !localPath.isEmpty
    }
}

/// 드래그 선택용 사각형입니다. Tier 1 코어라 CoreGraphics를 쓰지 않습니다.
public struct BrowserSelectionRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        // 드래그 방향과 무관하게 항상 양의 크기로 정규화합니다.
        self.x = width < 0 ? x + width : x
        self.y = height < 0 ? y + height : y
        self.width = abs(width)
        self.height = abs(height)
    }

    /// 두 모서리 점으로 만듭니다.
    public init(from startX: Double, _ startY: Double, to endX: Double, _ endY: Double) {
        self.init(
            x: min(startX, endX),
            y: min(startY, endY),
            width: abs(endX - startX),
            height: abs(endY - startY)
        )
    }

    public var maxX: Double {
        x + width
    }

    public var maxY: Double {
        y + height
    }

    public func intersects(_ other: BrowserSelectionRect) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }
}

/// 화면에 배치된 항목 하나의 프레임입니다.
public struct BrowserItemFrame: Equatable, Sendable {
    public var itemID: String
    public var rect: BrowserSelectionRect

    public init(itemID: String, rect: BrowserSelectionRect) {
        self.itemID = itemID
        self.rect = rect
    }
}

/// 드래그 사각형과 겹치는 항목을 고르는 순수 로직입니다.
public enum DragSelectionResolver {
    /// 드래그 시작 시점의 기존 선택(`baseSelectedIDs`)에 사각형과
    /// 겹치는 항목을 더한 집합을 돌려줍니다. 드래그를 되돌리면
    /// 겹치지 않게 된 항목은 빠지므로 실시간 미리보기로 쓸 수 있습니다.
    public static func selectedIDs(
        frames: [BrowserItemFrame],
        dragRect: BrowserSelectionRect,
        baseSelectedIDs: Set<String> = []
    ) -> Set<String> {
        var result = baseSelectedIDs
        for frame in frames where frame.rect.intersects(dragRect) {
            result.insert(frame.itemID)
        }
        return result
    }
}

// swiftlint:enable opening_brace
