import Foundation
import Observation
import VaultCore

/// 전송 엔진 경계입니다. 기본값은 목 데이터, 실연동은 코어 엔진을 씁니다.
///
/// 코어 `TransferEngine`의 초기화·실행기 주입 방식은 계약에 없어,
/// 목은 실제 엔진 대신 청크 단위로 진행을 흉내 내는 박스로 구동합니다.
public struct TransferActions: Sendable {
    /// 실제 전송 엔진에 연결된 액션인지 여부입니다.
    /// `false`이면 화면은 샘플 데이터 배너를 표시합니다.
    public var isLiveDataSource: Bool
    public var snapshot: @Sendable () async -> TransferQueueSnapshot
    public var statistics: @Sendable () async -> TransferStatistics
    public var etaSeconds: @Sendable () async -> TimeInterval?
    public var pauseAll: @Sendable () async -> Void
    public var resumeAll: @Sendable () async -> Void
    public var pauseBatch: @Sendable (_ batchID: String) async -> Void
    public var resumeBatch: @Sendable (_ batchID: String) async -> Void
    public var cancelBatch: @Sendable (_ batchID: String) async -> Void
    public var pauseItem: @Sendable (_ itemID: String) async -> Void
    public var resumeItem: @Sendable (_ itemID: String) async -> Void
    public var cancelItem: @Sendable (_ itemID: String) async -> Void
    public var retryItem: @Sendable (_ itemID: String) async -> Void
    public var retryFailed: @Sendable () async -> Void
    public var moveToFront: @Sendable (_ itemID: String) async -> Void
    public var clearCompleted: @Sendable () async -> Void
    public var resolveConflict: @Sendable (_ itemID: String, _ policy: TransferConflictPolicy) async -> Void
    public var setPerfLevel: @Sendable (_ level: TransferPerfLevel) async -> Void
    public var setRateLimits: @Sendable (
        _ uploadBytesPerSecond: Int64?,
        _ downloadBytesPerSecond: Int64?
    ) async -> Void
    /// 내려받은 폴더를 파일 앱에서 엽니다. 열었으면 `true`입니다.
    public var openDestination: @Sendable (_ batch: TransferBatch) async -> Bool = { _ in false }

    public init(
        isLiveDataSource: Bool = false,
        snapshot: @escaping @Sendable () async -> TransferQueueSnapshot,
        statistics: @escaping @Sendable () async -> TransferStatistics,
        etaSeconds: @escaping @Sendable () async -> TimeInterval?,
        pauseAll: @escaping @Sendable () async -> Void,
        resumeAll: @escaping @Sendable () async -> Void,
        pauseBatch: @escaping @Sendable (String) async -> Void,
        resumeBatch: @escaping @Sendable (String) async -> Void,
        cancelBatch: @escaping @Sendable (String) async -> Void,
        pauseItem: @escaping @Sendable (String) async -> Void,
        resumeItem: @escaping @Sendable (String) async -> Void,
        cancelItem: @escaping @Sendable (String) async -> Void,
        retryItem: @escaping @Sendable (String) async -> Void,
        retryFailed: @escaping @Sendable () async -> Void,
        moveToFront: @escaping @Sendable (String) async -> Void,
        clearCompleted: @escaping @Sendable () async -> Void,
        resolveConflict: @escaping @Sendable (String, TransferConflictPolicy) async -> Void,
        setPerfLevel: @escaping @Sendable (TransferPerfLevel) async -> Void,
        setRateLimits: @escaping @Sendable (Int64?, Int64?) async -> Void
    ) {
        self.isLiveDataSource = isLiveDataSource
        self.snapshot = snapshot
        self.statistics = statistics
        self.etaSeconds = etaSeconds
        self.pauseAll = pauseAll
        self.resumeAll = resumeAll
        self.pauseBatch = pauseBatch
        self.resumeBatch = resumeBatch
        self.cancelBatch = cancelBatch
        self.pauseItem = pauseItem
        self.resumeItem = resumeItem
        self.cancelItem = cancelItem
        self.retryItem = retryItem
        self.retryFailed = retryFailed
        self.moveToFront = moveToFront
        self.clearCompleted = clearCompleted
        self.resolveConflict = resolveConflict
        self.setPerfLevel = setPerfLevel
        self.setRateLimits = setRateLimits
    }

    /// 실제 코어 엔진 액션입니다.
    public static func live(engine: TransferEngine) -> TransferActions {
        TransferActions(
            isLiveDataSource: true,
            snapshot: { await engine.snapshot() },
            statistics: { await engine.statistics() },
            etaSeconds: { await engine.etaSeconds() },
            pauseAll: { await engine.pauseAll() },
            resumeAll: { await engine.resumeAll() },
            pauseBatch: { await engine.pause(batchID: $0) },
            resumeBatch: { await engine.resume(batchID: $0) },
            cancelBatch: { await engine.cancel(batchID: $0) },
            pauseItem: { await engine.pause(itemID: $0) },
            resumeItem: { await engine.resume(itemID: $0) },
            cancelItem: { await engine.cancel(itemID: $0) },
            retryItem: { await engine.retry(itemID: $0) },
            retryFailed: { await engine.retryFailed() },
            moveToFront: { await engine.moveToFront(itemID: $0) },
            clearCompleted: { await engine.clearCompleted() },
            resolveConflict: { await engine.resolveConflict(itemID: $0, policy: $1) },
            setPerfLevel: { await engine.setPerfLevel($0) },
            setRateLimits: {
                await engine.setRateLimits(
                    uploadBytesPerSecond: $0,
                    downloadBytesPerSecond: $1
                )
            }
        )
    }

    /// 목 액션입니다. 목 실행기로 실제 코어 엔진을 구동합니다.
    public static var mock: TransferActions {
        let box = MockTransferEngineBox()
        return TransferActions(
            snapshot: { await box.withEngine { await $0.snapshot() } },
            statistics: { await box.withEngine { await $0.statistics() } },
            etaSeconds: { await box.withEngine { await $0.etaSeconds() } },
            pauseAll: { await box.withEngine { await $0.pauseAll() } },
            resumeAll: { await box.withEngine { await $0.resumeAll() } },
            pauseBatch: { id in await box.withEngine { await $0.pause(batchID: id) } },
            resumeBatch: { id in await box.withEngine { await $0.resume(batchID: id) } },
            cancelBatch: { id in await box.withEngine { await $0.cancel(batchID: id) } },
            pauseItem: { id in await box.withEngine { await $0.pause(itemID: id) } },
            resumeItem: { id in await box.withEngine { await $0.resume(itemID: id) } },
            cancelItem: { id in await box.withEngine { await $0.cancel(itemID: id) } },
            retryItem: { id in await box.withEngine { await $0.retry(itemID: id) } },
            retryFailed: { await box.withEngine { await $0.retryFailed() } },
            moveToFront: { id in await box.withEngine { await $0.moveToFront(itemID: id) } },
            clearCompleted: { await box.withEngine { await $0.clearCompleted() } },
            resolveConflict: { id, policy in
                await box.withEngine { await $0.resolveConflict(itemID: id, policy: policy) }
            },
            setPerfLevel: { level in await box.withEngine { await $0.setPerfLevel(level) } },
            setRateLimits: { upload, download in
                await box.withEngine {
                    await $0.setRateLimits(
                        uploadBytesPerSecond: upload,
                        downloadBytesPerSecond: download
                    )
                }
            }
        )
    }
}

/// 미니 전송 바 표시 상태입니다.
public struct TransferMiniBarState: Equatable, Sendable {
    public var isVisible: Bool
    public var title: String
    public var progress: Double
    public var remainingCount: Int

    public init(isVisible: Bool, title: String, progress: Double, remainingCount: Int) {
        self.isVisible = isVisible
        self.title = title
        self.progress = progress
        self.remainingCount = remainingCount
    }
}

/// 전송 화면 뷰 모델입니다. 폴링으로 엔진 스냅샷을 반영합니다.
@MainActor
@Observable
public final class TransferViewModel {
    public internal(set) var snapshot = TransferQueueSnapshot(
        batches: [],
        perfLevel: .normal,
        uploadLimitBytesPerSecond: nil,
        downloadLimitBytesPerSecond: nil,
        isPaused: false
    )
    public internal(set) var statistics = TransferStatistics(
        completedCount: 0,
        failedCount: 0,
        skippedCount: 0,
        cancelledCount: 0,
        uploadedBytes: 0,
        downloadedBytes: 0
    )
    public internal(set) var etaSeconds: TimeInterval?
    /// 실연동 시 주입되는 설정입니다. 표시값은 스냅샷을 우선합니다.
    public let settings: TransferSettings?
    public internal(set) var errorMessage: String?
    /// 충돌 해결 다이얼로그 표시 여부입니다. 자동 덮어쓰기는 하지 않습니다.
    public var showsConflictDialog = false
    /// 최근 새로고침 구간에서 측정한 전송 속도(바이트/초)입니다.
    public internal(set) var measuredBytesPerSecond: Double?

    /// 샘플(목) 데이터 화면인지 여부입니다.
    public var showsSampleDataBanner: Bool {
        !actions.isLiveDataSource
    }

    /// 스냅샷을 읽을 때마다 부릅니다. 화면이 가려져 그려지지 않는 동안에도 불립니다.
    @ObservationIgnored
    public var onRefresh: ((TransferQueueSnapshot) -> Void)?
    @ObservationIgnored
    let actions: TransferActions
    @ObservationIgnored
    private var pollingTask: Task<Void, Never>?
    @ObservationIgnored
    private var lastTransferredBytes: Int64?
    @ObservationIgnored
    private var lastRefreshDate: Date?
    @ObservationIgnored
    var dismissedConflictItemID: String?

    public init(
        actions: TransferActions = .mock,
        settings: TransferSettings? = nil
    ) {
        self.actions = actions
        self.settings = settings
    }

    /// 실제 코어 엔진으로 구동합니다.
    public convenience init(engine: TransferEngine, settings: TransferSettings? = nil) {
        self.init(actions: .live(engine: engine), settings: settings)
    }

    deinit {
        pollingTask?.cancel()
    }

    // MARK: - 파생 표시

    /// 현재 전송 중인 항목입니다(최대 32개).
    public var activeItems: [TransferItem] {
        Array(snapshot.batches.flatMap(\.activeItems).prefix(32))
    }

    public var overallProgress: Double {
        let total = snapshot.batches.reduce(Int64(0)) { $0 + $1.totalBytes }
        guard total > 0 else {
            return 0
        }
        let transferred = snapshot.batches.reduce(Int64(0)) { $0 + $1.transferredBytes }
        return min(max(Double(transferred) / Double(total), 0), 1)
    }

    public var remainingItemCount: Int {
        snapshot.batches.reduce(0) { count, batch in
            count + batch.items.count { item in
                switch item.state {
                case .waiting, .running, .paused, .asking: true
                case .done, .skipped, .failed, .cancelled: false
                }
            }
        }
    }

    public var hasActiveTransfers: Bool {
        snapshot.batches.contains { batch in
            switch batch.state {
            case .waiting, .scanning, .asking, .running, .paused, .offline, .waitingQuota:
                true
            case .done, .failed, .cancelled:
                false
            }
        }
    }

    /// 충돌 해결을 기다리는 첫 항목입니다.
    public var conflictItem: TransferItem? {
        snapshot.batches.lazy.flatMap(\.items).first { $0.state == .asking }
    }

    public var perfLevel: TransferPerfLevel {
        snapshot.perfLevel
    }

    public var uploadLimitMegabytesPerSecond: Double? {
        snapshot.uploadLimitBytesPerSecond.map { Double($0) / 1_048_576 }
    }

    public var downloadLimitMegabytesPerSecond: Double? {
        snapshot.downloadLimitBytesPerSecond.map { Double($0) / 1_048_576 }
    }

    public var speedText: String {
        guard let measuredBytesPerSecond, measuredBytesPerSecond > 0 else {
            return "속도 측정 중"
        }
        let formatted = ByteCountFormatter.string(
            fromByteCount: Int64(measuredBytesPerSecond),
            countStyle: .file
        )
        return "초당 \(formatted)"
    }

    public var etaText: String {
        Self.etaText(for: etaSeconds)
    }

    /// 끝난 올리기 수입니다. 늘어나면 보관함 목록을 새로 고칩니다.
    public var finishedUploadCount: Int {
        snapshot.batches.count { $0.direction == .upload && ($0.state == .done || $0.state == .failed) }
    }

    public var summaryTitle: String {
        if !hasActiveTransfers {
            return "진행 중인 전송 없음"
        }
        return snapshot.isPaused ? "전송 일시정지됨" : "전송 중"
    }

    public var miniBarState: TransferMiniBarState {
        let representative = snapshot.batches.first { batch in
            switch batch.state {
            case .running, .scanning, .asking, .waiting, .paused, .offline, .waitingQuota:
                true
            case .done, .failed, .cancelled:
                false
            }
        }
        return TransferMiniBarState(
            isVisible: hasActiveTransfers,
            title: representative.map { "\($0.direction.koreanTitle) 중 · \($0.title)" }
                ?? "전송",
            progress: overallProgress,
            remainingCount: remainingItemCount
        )
    }

    /// ETA를 한국어 문구로 바꿉니다. 예: `약 3분 남음`
    public nonisolated static func etaText(for seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds > 0 else {
            return "남은 시간 계산 중"
        }
        if seconds < 60 {
            return "약 \(max(Int(seconds.rounded()), 1))초 남음"
        }
        if seconds < 3_600 {
            return "약 \(Int((seconds / 60).rounded()))분 남음"
        }
        let hours = Int(seconds) / 3_600
        let minutes = (Int(seconds) % 3_600) / 60
        return minutes > 0 ? "약 \(hours)시간 \(minutes)분 남음" : "약 \(hours)시간 남음"
    }

    // MARK: - 새로고침·폴링

    public func refresh() async {
        let newSnapshot = await actions.snapshot()
        let now = Date()
        let transferred = newSnapshot.batches.reduce(Int64(0)) { $0 + $1.transferredBytes }
        measureSpeed(transferred: transferred, at: now, isRunning: newSnapshot.batches.contains { $0.state == .running })
        update(\.snapshot, to: newSnapshot)
        onRefresh?(newSnapshot)
        await update(\.statistics, to: actions.statistics())
        await update(\.etaSeconds, to: actions.etaSeconds())
        updateConflictPresentation()
    }

    /// 바이트는 조각 하나가 끝날 때마다 늘어나므로, 새로고침 간격이 아니라 늘어난 간격으로 속도를 잽니다.
    private func measureSpeed(transferred: Int64, at now: Date, isRunning: Bool) {
        guard isRunning, let lastBytes = lastTransferredBytes, let lastDate = lastRefreshDate, transferred >= lastBytes else {
            update(\.measuredBytesPerSecond, to: nil)
            lastTransferredBytes = transferred
            lastRefreshDate = now
            return
        }
        let elapsed = now.timeIntervalSince(lastDate)
        // 30초 동안 그대로면 멈춘 것이므로 옛 속도를 계속 보여 주지 않습니다.
        guard elapsed >= 1, transferred > lastBytes || elapsed > 30 else {
            return
        }
        update(\.measuredBytesPerSecond, to: Double(transferred - lastBytes) / elapsed)
        lastTransferredBytes = transferred
        lastRefreshDate = now
    }

    /// 값이 바뀔 때만 대입합니다. 폴링이 0.5초마다 돌아, 같은 값을 다시 넣으면
    /// 전송이 없어도 화면 전체가 계속 다시 그려집니다(이슈 #12).
    private func update<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<TransferViewModel, Value>,
        to value: Value
    ) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    /// 0.5초 간격 폴링을 시작합니다. 이미 돌고 있으면 무시합니다.
    public func startPolling() {
        guard pollingTask == nil else {
            return
        }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    break
                }
            }
        }
    }

    public func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    public var isPolling: Bool {
        pollingTask != nil
    }

    private func updateConflictPresentation() {
        guard let conflictItem else {
            showsConflictDialog = false
            dismissedConflictItemID = nil
            return
        }
        if dismissedConflictItemID != conflictItem.id {
            showsConflictDialog = true
        }
    }

    // MARK: - 목 데이터

    /// 업로드·다운로드 배치와 충돌(`asking`) 항목을 담은 샘플입니다.
    public nonisolated static func mockSnapshot(now: Date = Date()) -> TransferQueueSnapshot {
        TransferMockData.snapshot(now: now)
    }
}
