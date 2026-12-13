import Foundation
import VaultCore
#if canImport(BackgroundTasks) && os(iOS)
    // BGTask/BGTaskScheduler는 아직 Sendable로 선언되지 않았습니다.
    // 작업 객체는 등록 핸들러 안에서만 쓰고 잠금 박스로 감싸므로
    // @preconcurrency로 격리 경고를 낮춥니다.
    @preconcurrency import BackgroundTasks
#endif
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

/// 백그라운드 전송 연장 예약 경계입니다.
public protocol TransferBackgroundScheduling: Sendable {
    /// 백그라운드 계속 작업을 예약합니다. 이미 예약돼 있으면 교체됩니다.
    func scheduleContinuation()
    /// 예약된 백그라운드 계속 작업을 취소합니다.
    func cancelContinuation()
}

/// 아무것도 하지 않는 스케줄러입니다(macOS·Linux·미지원 환경 폴백).
public struct NoopTransferBackgroundScheduler: TransferBackgroundScheduling {
    public init() {}
    public func scheduleContinuation() {}
    public func cancelContinuation() {}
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

/// 전송 상태 변화를 Live Activity와 백그라운드 예약에 함께 반영합니다.
///
/// 남은 작업이 있으면 Live Activity를 시작(또는 갱신)하고 백그라운드
/// 계속 작업을 예약합니다. 남은 작업이 없으면 Live Activity를 끝내고
/// 예약을 취소합니다. 전송 엔진 스냅샷이 바뀔 때마다 `apply`를
/// 호출하면 됩니다. 플랫폼 어댑터는 팩토리 함수로 주입합니다.
public actor TransferLiveActivityCoordinator {
    private let controller: any TransferLiveActivityControlling
    private let scheduler: any TransferBackgroundScheduling
    private var isActivityActive = false

    public init(
        controller: any TransferLiveActivityControlling,
        scheduler: any TransferBackgroundScheduling
    ) {
        self.controller = controller
        self.scheduler = scheduler
    }

    /// 플랫폼에 맞는 어댑터로 만든 코디네이터입니다.
    public init() {
        controller = makeTransferLiveActivityController()
        scheduler = makeTransferBackgroundScheduler()
    }

    /// Live Activity가 표시 중인지 여부입니다.
    public var isActive: Bool {
        isActivityActive
    }

    /// 큐 스냅샷을 표시 상태로 바꿔 반영합니다.
    public func apply(snapshot: TransferQueueSnapshot, etaSeconds: TimeInterval? = nil) async {
        await apply(state: TransferLiveActivityState(snapshot: snapshot, etaSeconds: etaSeconds))
    }

    /// 표시 상태를 반영합니다.
    public func apply(state: TransferLiveActivityState) async {
        guard state.hasRemainingWork else {
            await finish(state: state)
            return
        }
        if isActivityActive {
            await controller.update(state: state)
        } else {
            await controller.start(state: state)
            isActivityActive = true
        }
        scheduler.scheduleContinuation()
    }

    /// Live Activity를 끝내고 백그라운드 예약을 취소합니다.
    public func finish(state: TransferLiveActivityState) async {
        if isActivityActive {
            await controller.end(state: state)
            isActivityActive = false
        }
        scheduler.cancelContinuation()
    }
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

/// 플랫폼에 맞는 백그라운드 스케줄러를 만듭니다(iOS 외에는 Noop).
public func makeTransferBackgroundScheduler() -> any TransferBackgroundScheduling {
    #if canImport(BackgroundTasks) && os(iOS)
        TransferBackgroundTaskAdapter()
    #else
        NoopTransferBackgroundScheduler()
    #endif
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

/// 앱 시작 시 백그라운드 작업 핸들러를 한 번 등록하는 진입점입니다.
///
/// `BGTaskScheduler` 등록은 앱 실행 초기(런치 완료 전)에 해야 하므로
/// 앱 `init`에서 호출하세요. iOS가 아닌 플랫폼에서는 아무것도 하지 않습니다.
public enum TransferBackgroundRegistration {
    /// `project.yml`의 `BGTaskSchedulerPermittedIdentifiers`와 같아야 합니다.
    public static let taskIdentifier = "local.cloudvault.transfer-continuation"

    /// - Parameter handler: 백그라운드 시간이 주어졌을 때 실행할 작업입니다.
    ///   만료되면 내부 `Task`가 취소되므로 핸들러는 취소에 협조해야 합니다.
    /// - Returns: 등록 성공 여부입니다(미지원 플랫폼에서는 `false`).
    @discardableResult
    public static func register(
        handler: @escaping @Sendable () async -> Void = {}
    ) -> Bool {
        #if canImport(BackgroundTasks) && os(iOS)
            TransferBackgroundTaskAdapter.register(handler: handler)
        #else
            _ = handler
            return false
        #endif
    }
}

#if canImport(BackgroundTasks) && os(iOS)
    /// `BGProcessingTask` 기반 백그라운드 전송 연장 어댑터(iOS 전용)입니다.
    public struct TransferBackgroundTaskAdapter: TransferBackgroundScheduling {
        public static let identifier = TransferBackgroundRegistration.taskIdentifier

        public init() {}

        /// 런치 핸들러를 등록합니다. 앱 실행 초기에 한 번만 호출하세요.
        @discardableResult
        public static func register(
            handler: @escaping @Sendable () async -> Void
        ) -> Bool {
            BGTaskScheduler.shared.register(
                forTaskWithIdentifier: identifier,
                using: nil
            ) { task in
                // BGTask는 Sendable이 아니므로 박스로 감싸 Task에 넘깁니다.
                let box = BackgroundTaskBox(task: task)
                let work = Task {
                    await handler()
                    box.task.setTaskCompleted(success: !Task.isCancelled)
                }
                task.expirationHandler = {
                    work.cancel()
                }
            }
        }

        public func scheduleContinuation() {
            let request = BGProcessingTaskRequest(identifier: Self.identifier)
            request.requiresNetworkConnectivity = true
            request.requiresExternalPower = false
            // 제출 실패(중복 예약 등)는 치명적이지 않습니다. 다음 포그라운드
            // 진입이나 전송 상태 변화 때 다시 예약합니다.
            try? BGTaskScheduler.shared.submit(request)
        }

        public func cancelContinuation() {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        }
    }

    /// `BGTask`를 동시성 경계 너머로 넘기기 위한 박스입니다.
    /// 작업 객체 자체는 시스템이 소유하며 완료 표시만 호출합니다.
    private final class BackgroundTaskBox: @unchecked Sendable {
        let task: BGTask

        init(task: BGTask) {
            self.task = task
        }
    }
#endif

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
