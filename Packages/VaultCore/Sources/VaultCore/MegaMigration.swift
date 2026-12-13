import Foundation
import VaultCrypto

/// MEGA 원격 항목 하나입니다.
///
/// `id`는 불투명 식별자입니다. 오류 메시지, 리포트, UI에 절대 노출하지 마세요.
/// 이름과 상대 경로는 NFC로 정규화됩니다.
public struct MegaRemoteItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var relativePath: String
    public var isDirectory: Bool
    public var size: Int64

    public init(
        id: String,
        name: String,
        relativePath: String? = nil,
        isDirectory: Bool = false,
        size: Int64 = 0
    ) {
        let normalizer = VaultNameNormalizer()
        self.id = id
        self.name = normalizer.normalizedName(name)
        self.relativePath = normalizer.normalizedName(relativePath ?? name)
        self.isDirectory = isDirectory
        self.size = max(0, size)
    }

    /// 루트 바로 아래 항목인지 여부입니다.
    public var isRootLevel: Bool {
        !relativePath.contains("/")
    }
}

/// MEGA 계정 연결 경계입니다.
///
/// 자격증명은 어댑터가 Keychain에 보관하며 코어에 저장하지 않습니다.
/// 코어는 항목 목록만 받습니다.
public protocol MegaAccountConnecting: Sendable {
    func listItems() async throws -> [MegaRemoteItem]
}

/// MEGA 마이그레이션 오류입니다. 항목 ID나 자격증명을 담지 않습니다.
public enum MegaMigrationError: Error, Equatable, Sendable, LocalizedError {
    case connectionFailed(message: String)
    case notConnected

    public var koreanMessage: String {
        switch self {
        case let .connectionFailed(message):
            message
        case .notConnected: "MEGA 계정에 연결되어 있지 않습니다."
        }
    }

    public var errorDescription: String? {
        koreanMessage
    }
}

/// 테스트와 UI 목업용 가짜 MEGA 커넥터입니다.
public struct MockMegaConnector: MegaAccountConnecting {
    public var items: [MegaRemoteItem]
    /// 설정하면 `listItems()`가 이 메시지로 실패합니다.
    public var failureMessage: String?

    public init(items: [MegaRemoteItem] = [], failureMessage: String? = nil) {
        self.items = items
        self.failureMessage = failureMessage
    }

    /// UI 목업용 샘플 데이터입니다.
    public static func sample() -> MockMegaConnector {
        MockMegaConnector(items: [
            MegaRemoteItem(id: "mock-folder-1", name: "사진", isDirectory: true),
            MegaRemoteItem(
                id: "mock-file-1",
                name: "가족사진.jpg",
                relativePath: "사진/가족사진.jpg",
                size: 2_400_000
            ),
            MegaRemoteItem(id: "mock-file-2", name: "메모.txt", size: 1_024),
        ])
    }

    public func listItems() async throws -> [MegaRemoteItem] {
        if let failureMessage {
            throw MegaMigrationError.connectionFailed(message: failureMessage)
        }
        return items
    }
}

/// 마이그레이션 대상 범위입니다.
public enum MegaMigrationScope: String, Codable, CaseIterable, Sendable {
    /// 모든 항목입니다.
    case all
    /// 폴더와 그 하위 항목만입니다. 루트 파일은 제외합니다.
    case foldersOnly
    /// 루트 바로 아래 파일만입니다.
    case rootFilesOnly

    public var koreanTitle: String {
        switch self {
        case .all: "전체"
        case .foldersOnly: "폴더만"
        case .rootFilesOnly: "루트 파일만"
        }
    }

    public func includes(_ item: MegaRemoteItem) -> Bool {
        switch self {
        case .all:
            true
        case .foldersOnly:
            item.isDirectory || !item.isRootLevel
        case .rootFilesOnly:
            !item.isDirectory && item.isRootLevel
        }
    }
}

/// MEGA 마이그레이션 옵션입니다.
public struct MegaMigrationOptions: Codable, Equatable, Sendable {
    public var scope: MegaMigrationScope

    public init(scope: MegaMigrationScope = .all) {
        self.scope = scope
    }
}

/// 마이그레이션 전체 상태입니다.
public enum MegaMigrationState: String, Codable, Sendable {
    case idle
    case running
    case paused
    case waitingQuota
    case done
    case failed
    case cancelled

    public var koreanTitle: String {
        switch self {
        case .idle: "대기 중"
        case .running: "마이그레이션 중"
        case .paused: "일시정지됨"
        case .waitingQuota: "할당량 대기 중"
        case .done: "완료"
        case .failed: "실패"
        case .cancelled: "취소됨"
        }
    }
}

/// 마이그레이션 항목 상태입니다.
public enum MegaItemState: String, Codable, Sendable {
    case waiting
    case running
    case done
    case failed
    case cancelled

    public var koreanTitle: String {
        switch self {
        case .waiting: "대기 중"
        case .running: "전송 중"
        case .done: "완료"
        case .failed: "실패"
        case .cancelled: "취소됨"
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .done, .failed, .cancelled:
            true
        case .waiting, .running:
            false
        }
    }
}

/// 큐에 들어간 마이그레이션 항목입니다.
public struct MegaMigrationItem: Codable, Equatable, Identifiable, Sendable {
    public var remote: MegaRemoteItem
    public var state: MegaItemState
    public var attemptCount: Int
    /// 사용자에게 보여 줄 한국어 오류 메시지입니다. 항목 ID를 담지 않습니다.
    public var errorMessage: String?

    public var id: String {
        remote.id
    }

    public init(
        remote: MegaRemoteItem,
        state: MegaItemState = .waiting,
        attemptCount: Int = 0,
        errorMessage: String? = nil
    ) {
        self.remote = remote
        self.state = state
        self.attemptCount = attemptCount
        self.errorMessage = errorMessage
    }
}

/// 마이그레이션 큐 영속 스냅샷입니다.
///
/// 원격 항목 ID를 포함하므로 기기 로컬에만 저장하고 리포트에 넣지 마세요.
public struct MegaMigrationSnapshot: Codable, Equatable, Sendable {
    public var state: MegaMigrationState
    public var items: [MegaMigrationItem]
    public var options: MegaMigrationOptions
    public var quotaRetryAt: Date?

    public init(
        state: MegaMigrationState = .idle,
        items: [MegaMigrationItem] = [],
        options: MegaMigrationOptions = MegaMigrationOptions(),
        quotaRetryAt: Date? = nil
    ) {
        self.state = state
        self.items = items
        self.options = options
        self.quotaRetryAt = quotaRetryAt
    }
}

/// MEGA 마이그레이션 큐 상태 머신입니다.
///
/// 실제 다운로드·업로드는 어댑터 실행기가 맡고, 코어는 항목 상태 전이와
/// 할당량 대기, 재시도, 전송 배치 변환만 담당합니다.
public actor MegaMigrationQueue {
    public private(set) var state: MegaMigrationState
    public private(set) var items: [MegaMigrationItem]
    public private(set) var options: MegaMigrationOptions
    public private(set) var quotaRetryAt: Date?

    public init(options: MegaMigrationOptions = MegaMigrationOptions()) {
        state = .idle
        items = []
        self.options = options
        quotaRetryAt = nil
    }

    /// 영속 스냅샷에서 복원합니다. 실행 중이던 항목은 대기로 되돌립니다.
    public init(snapshot: MegaMigrationSnapshot) {
        state = snapshot.state == .running ? .paused : snapshot.state
        items = snapshot.items.map { item in
            var restored = item
            if restored.state == .running {
                restored.state = .waiting
            }
            return restored
        }
        options = snapshot.options
        quotaRetryAt = snapshot.quotaRetryAt
    }

    // MARK: - 큐 투입

    /// 항목을 범위에 맞게 걸러 큐에 넣습니다. 이미 있는 ID는 건너뜁니다.
    ///
    /// 새로 들어간 항목 수를 돌려줍니다.
    @discardableResult
    public func enqueue(
        _ remoteItems: [MegaRemoteItem],
        options: MegaMigrationOptions? = nil
    ) -> Int {
        if let options {
            self.options = options
        }
        let knownIDs = Set(items.map(\.id))
        let fresh = remoteItems.filter {
            self.options.scope.includes($0) && !knownIDs.contains($0.id)
        }
        items.append(contentsOf: fresh.map { MegaMigrationItem(remote: $0) })
        if !fresh.isEmpty, state == .idle || state == .done || state == .cancelled || state == .failed {
            state = .running
            quotaRetryAt = nil
        }
        return fresh.count
    }

    /// 커넥터에서 목록을 받아 큐에 넣습니다.
    @discardableResult
    public func enqueue(
        from connector: any MegaAccountConnecting,
        options: MegaMigrationOptions? = nil
    ) async throws -> Int {
        let remoteItems = try await connector.listItems()
        return enqueue(remoteItems, options: options)
    }

    // MARK: - 전체 제어

    public func pause() {
        guard state == .running || state == .waitingQuota else {
            return
        }
        state = .paused
        quotaRetryAt = nil
        for index in items.indices where items[index].state == .running {
            items[index].state = .waiting
        }
    }

    public func resume() {
        guard state == .paused else {
            return
        }
        state = items.contains(where: { $0.state == .waiting }) ? .running : .done
    }

    public func cancel() {
        guard state != .done, state != .cancelled else {
            return
        }
        state = .cancelled
        quotaRetryAt = nil
        for index in items.indices where !items[index].state.isTerminal {
            items[index].state = .cancelled
        }
    }

    /// 실패한 항목을 다시 대기 상태로 돌립니다. 되돌린 개수를 돌려줍니다.
    @discardableResult
    public func retryFailed() -> Int {
        var retried = 0
        for index in items.indices where items[index].state == .failed {
            items[index].state = .waiting
            items[index].errorMessage = nil
            retried += 1
        }
        if retried > 0 {
            state = .running
            quotaRetryAt = nil
        }
        return retried
    }

    /// 할당량 초과로 지정 시각까지 대기합니다.
    public func markQuotaWaiting(until retryAt: Date) {
        guard state == .running || state == .paused else {
            return
        }
        state = .waitingQuota
        quotaRetryAt = retryAt
        for index in items.indices where items[index].state == .running {
            items[index].state = .waiting
        }
    }

    /// 할당량 대기 시간이 지났으면 재개합니다. 재개했으면 `true`입니다.
    @discardableResult
    public func resumeAfterQuota(now: Date = Date()) -> Bool {
        guard state == .waitingQuota, let quotaRetryAt, now >= quotaRetryAt else {
            return false
        }
        self.quotaRetryAt = nil
        state = items.contains(where: { $0.state == .waiting }) ? .running : .done
        return true
    }

    // MARK: - 항목 전이 (실행기용)

    /// 다음에 실행할 대기 항목입니다. 상태는 바꾸지 않습니다.
    public func nextWaitingItem() -> MegaMigrationItem? {
        guard state == .running else {
            return nil
        }
        return items.first(where: { $0.state == .waiting })
    }

    @discardableResult
    public func markRunning(itemID: String) -> Bool {
        guard state == .running,
              let index = items.firstIndex(where: { $0.id == itemID && $0.state == .waiting })
        else {
            return false
        }
        items[index].state = .running
        items[index].attemptCount += 1
        items[index].errorMessage = nil
        return true
    }

    @discardableResult
    public func markDone(itemID: String) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == itemID && !$0.state.isTerminal }) else {
            return false
        }
        items[index].state = .done
        items[index].errorMessage = nil
        updateOverallState()
        return true
    }

    @discardableResult
    public func markFailed(itemID: String, message: String) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == itemID && !$0.state.isTerminal }) else {
            return false
        }
        items[index].state = .failed
        // 실수로 섞인 항목 ID가 오류 메시지에 남지 않게 제거합니다.
        items[index].errorMessage = message.replacingOccurrences(of: itemID, with: "항목")
        updateOverallState()
        return true
    }

    private func updateOverallState() {
        guard state == .running, !items.isEmpty,
              items.allSatisfy(\.state.isTerminal)
        else {
            return
        }
        state = items.contains(where: { $0.state == .failed }) ? .failed : .done
    }
}

public extension MegaMigrationQueue {
    /// 완료 항목 비율(0...1)입니다.
    var progress: Double {
        guard !items.isEmpty else {
            return state == .done ? 1 : 0
        }
        let finished = items.count(where: { $0.state == .done || $0.state == .cancelled })
        return Double(finished) / Double(items.count)
    }

    func snapshot() -> MegaMigrationSnapshot {
        MegaMigrationSnapshot(
            state: state,
            items: items,
            options: options,
            quotaRetryAt: quotaRetryAt
        )
    }

    // MARK: - 전송 배치 변환

    /// 남은 항목(대기·실행 중·실패)을 업로드 전송 배치로 변환합니다.
    ///
    /// 원격 ID는 `sourceReference` 불투명 참조로만 들어가며 노출하면 안 됩니다.
    func makeTransferBatch(
        destinationParentID: String?,
        batchID: String = UUID().uuidString,
        title: String = "MEGA 마이그레이션"
    ) -> TransferBatch {
        let transferItems = items
            .filter { $0.state == .waiting || $0.state == .running || $0.state == .failed }
            .map { item in
                TransferItem(
                    batchID: batchID,
                    direction: .upload,
                    name: item.remote.name,
                    relativePath: item.remote.relativePath,
                    isDirectory: item.remote.isDirectory,
                    sourceReference: item.remote.id,
                    destinationParentID: destinationParentID,
                    totalBytes: item.remote.size
                )
            }
        return TransferBatch(
            id: batchID,
            direction: .upload,
            title: title,
            state: .waiting,
            items: transferItems
        )
    }
}
