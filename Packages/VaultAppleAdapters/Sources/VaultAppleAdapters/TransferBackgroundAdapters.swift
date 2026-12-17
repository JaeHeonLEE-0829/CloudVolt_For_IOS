import Foundation
import VaultCore
#if canImport(ActivityKit) && os(iOS)
    // Activity는 Sendable이 아니지만 어댑터 액터 안에만 보관합니다.
    @preconcurrency import ActivityKit
#endif
#if canImport(Network)
    // NWPathMonitor/NWPath는 Sendable이 아닙니다. 모니터는 전용 큐에서만
    // 시작·취소하고 상태는 잠금 박스로 주고받습니다.
    @preconcurrency import Network
#endif

/// Live Activity와 백그라운드 연장 표시에 쓰는 순수 상태 모델입니다.
///
/// Apple 전용 프레임워크에 의존하지 않아 모든 플랫폼에서 컴파일·테스트됩니다.
/// `TransferDirection`이 `Codable`이라는 코어 계약을 전제합니다.
public struct TransferLiveActivityState: Codable, Equatable, Sendable {
    public var batchTitle: String
    public var direction: TransferDirection
    /// 0...1로 클램프된 전체 진행률입니다.
    public var progress: Double
    public var transferredBytes: Int64
    public var totalBytes: Int64
    /// 현재 전송 중인 파일 수입니다(최대 32).
    public var activeFileCount: Int
    /// 아직 끝나지 않은 파일 수입니다.
    public var remainingFileCount: Int
    public var etaSeconds: TimeInterval?

    public init(
        batchTitle: String,
        direction: TransferDirection,
        progress: Double,
        transferredBytes: Int64,
        totalBytes: Int64,
        activeFileCount: Int,
        remainingFileCount: Int,
        etaSeconds: TimeInterval? = nil
    ) {
        self.batchTitle = batchTitle
        self.direction = direction
        self.progress = min(max(progress, 0), 1)
        self.transferredBytes = max(transferredBytes, 0)
        self.totalBytes = max(totalBytes, 0)
        self.activeFileCount = min(max(activeFileCount, 0), 32)
        self.remainingFileCount = max(remainingFileCount, 0)
        self.etaSeconds = etaSeconds
    }

    /// 큐 스냅샷에서 표시 상태를 파생합니다.
    ///
    /// 제목·방향은 진행 중(또는 대기·일시정지·오프라인·할당량 대기)인
    /// 첫 배치를 따르고, 진행률·바이트는 전체 배치 합산입니다.
    public init(snapshot: TransferQueueSnapshot, etaSeconds: TimeInterval? = nil) {
        let representative = snapshot.batches.first { batch in
            switch batch.state {
            case .running, .scanning, .asking, .waiting, .paused, .offline, .waitingQuota:
                true
            case .done, .failed, .cancelled:
                false
            }
        } ?? snapshot.batches.first
        let total = snapshot.batches.reduce(Int64(0)) { $0 + $1.totalBytes }
        let transferred = snapshot.batches.reduce(Int64(0)) { $0 + $1.transferredBytes }
        let active = snapshot.batches.reduce(0) { $0 + $1.activeItems.count }
        let remaining = snapshot.batches.reduce(0) { count, batch in
            count + batch.items.count { item in
                switch item.state {
                case .waiting, .running, .paused, .asking:
                    true
                case .done, .skipped, .failed, .cancelled:
                    false
                }
            }
        }
        self.init(
            batchTitle: representative?.title ?? "전송",
            direction: representative?.direction ?? .upload,
            progress: total > 0 ? Double(transferred) / Double(total) : 0,
            transferredBytes: transferred,
            totalBytes: total,
            activeFileCount: active,
            remainingFileCount: remaining,
            etaSeconds: etaSeconds
        )
    }

    /// 예: `42%`
    public var progressPercentText: String {
        "\(Int((progress * 100).rounded()))%"
    }

    /// 남은 파일이 있어 Live Activity를 유지할 가치가 있는지 여부입니다.
    public var hasRemainingWork: Bool {
        remainingFileCount > 0
    }
}

/// Live Activity 제어 경계입니다.
public protocol TransferLiveActivityControlling: Sendable {
    func start(state: TransferLiveActivityState) async
    func update(state: TransferLiveActivityState) async
    func end(state: TransferLiveActivityState) async
}

/// 아무것도 하지 않는 Live Activity 컨트롤러입니다.
public struct NoopTransferLiveActivityController: TransferLiveActivityControlling {
    public init() {}
    public func start(state _: TransferLiveActivityState) async {}
    public func update(state _: TransferLiveActivityState) async {}
    public func end(state _: TransferLiveActivityState) async {}
}

/// 네트워크 도달 가능성 상태입니다.
public enum TransferNetworkState: Equatable, Sendable {
    case online
    case offline
    /// 저데이터 모드 등 제약이 걸린 연결입니다.
    case constrained

    public var koreanTitle: String {
        switch self {
        case .online: "온라인"
        case .offline: "오프라인"
        case .constrained: "제약된 연결"
        }
    }
}

/// 네트워크 상태 조회 경계입니다. 코어 엔진의 오프라인 전환 판단에 씁니다.
public protocol TransferNetworkMonitoring: Sendable {
    func currentState() async -> TransferNetworkState
}

/// 고정값을 돌려주는 목 모니터입니다.
public struct FixedTransferNetworkMonitor: TransferNetworkMonitoring {
    public var state: TransferNetworkState

    public init(state: TransferNetworkState = .online) {
        self.state = state
    }

    public func currentState() async -> TransferNetworkState {
        state
    }
}

/// 플랫폼에 맞는 Live Activity 컨트롤러를 만듭니다(iOS 외에는 Noop).
public func makeTransferLiveActivityController() -> any TransferLiveActivityControlling {
    #if canImport(ActivityKit) && os(iOS)
        TransferLiveActivityAdapter()
    #else
        NoopTransferLiveActivityController()
    #endif
}

/// 플랫폼에 맞는 네트워크 모니터를 만듭니다(미지원 환경에서는 온라인 고정).
public func makeTransferNetworkMonitor() -> any TransferNetworkMonitoring {
    #if canImport(Network)
        TransferNetworkMonitorAdapter()
    #else
        FixedTransferNetworkMonitor()
    #endif
}

#if canImport(ActivityKit) && os(iOS)
    /// Live Activity 속성입니다. 동적 상태는 어댑터 래퍼로 감쌉니다.
    ///
    /// 코어 `TransferDirection`의 `Hashable` 여부가 계약에 없어,
    /// `ContentState`는 원시 타입만 담은 래퍼로 정의합니다.
    public struct CloudVaultTransferAttributes: ActivityAttributes {
        public struct ContentState: Codable, Hashable, Sendable {
            public var batchTitle: String
            public var directionTitle: String
            public var isUpload: Bool
            public var progress: Double
            public var transferredBytes: Int64
            public var totalBytes: Int64
            public var activeFileCount: Int
            public var remainingFileCount: Int
            public var etaSeconds: TimeInterval?

            public init(state: TransferLiveActivityState) {
                batchTitle = state.batchTitle
                directionTitle = state.direction.koreanTitle
                isUpload = state.direction == .upload
                progress = state.progress
                transferredBytes = state.transferredBytes
                totalBytes = state.totalBytes
                activeFileCount = state.activeFileCount
                remainingFileCount = state.remainingFileCount
                etaSeconds = state.etaSeconds
            }

            /// 예: `42%`
            public var progressPercentText: String {
                "\(Int((min(max(progress, 0), 1) * 100).rounded()))%"
            }

            /// 남은 파일이 있는지 여부입니다.
            public var hasRemainingWork: Bool {
                remainingFileCount > 0
            }
        }

        public var batchTitle: String

        public init(batchTitle: String) {
            self.batchTitle = batchTitle
        }
    }

    /// ActivityKit 기반 Live Activity 어댑터(iOS 전용)입니다.
    ///
    /// `Activity` 객체는 이 액터 안에만 보관합니다. 사용자가 Live Activity를
    /// 꺼 두었거나 요청이 실패하면 조용히 무시합니다(전송 자체와 무관).
    public actor TransferLiveActivityAdapter: TransferLiveActivityControlling {
        private var activity: Activity<CloudVaultTransferAttributes>?

        public init() {}

        public func start(state: TransferLiveActivityState) async {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                return
            }
            if activity != nil {
                await update(state: state)
                return
            }
            let attributes = CloudVaultTransferAttributes(batchTitle: state.batchTitle)
            let content = ActivityContent(
                state: CloudVaultTransferAttributes.ContentState(state: state),
                staleDate: nil
            )
            activity = try? Activity.request(attributes: attributes, content: content)
        }

        public func update(state: TransferLiveActivityState) async {
            guard let activity else {
                await start(state: state)
                return
            }
            let content = ActivityContent(
                state: CloudVaultTransferAttributes.ContentState(state: state),
                staleDate: nil
            )
            await activity.update(content)
        }

        public func end(state: TransferLiveActivityState) async {
            guard let activity else {
                return
            }
            self.activity = nil
            let content = ActivityContent(
                state: CloudVaultTransferAttributes.ContentState(state: state),
                staleDate: nil
            )
            await activity.end(content, dismissalPolicy: .immediate)
        }
    }
#endif

#if canImport(Network)
    /// `NWPathMonitor` 기반 네트워크 모니터입니다.
    ///
    /// 모니터는 전용 큐에서 시작하고, 최신 상태는 잠금 박스에 보관합니다.
    public final class TransferNetworkMonitorAdapter: TransferNetworkMonitoring, @unchecked Sendable {
        private let monitor = NWPathMonitor()
        private let queue = DispatchQueue(label: "local.cloudvault.transfer-network")
        private let lock = NSLock()
        private var latestState: TransferNetworkState = .online

        public init() {
            monitor.pathUpdateHandler = { [weak self] path in
                self?.store(Self.state(for: path))
            }
            monitor.start(queue: queue)
            store(Self.state(for: monitor.currentPath))
        }

        deinit {
            monitor.cancel()
        }

        public func currentState() async -> TransferNetworkState {
            lock.withLock { latestState }
        }

        private func store(_ state: TransferNetworkState) {
            lock.withLock { latestState = state }
        }

        private static func state(for path: NWPath) -> TransferNetworkState {
            guard path.status == .satisfied else {
                return .offline
            }
            return path.isConstrained ? .constrained : .online
        }
    }
#endif
