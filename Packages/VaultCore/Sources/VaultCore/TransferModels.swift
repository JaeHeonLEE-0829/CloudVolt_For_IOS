import DriveClient
import Foundation
import VaultCrypto

/// 전송 방향입니다.
public enum TransferDirection: String, Codable, CaseIterable, Sendable {
    case upload
    case download

    public var koreanTitle: String {
        switch self {
        case .upload:
            "업로드"
        case .download:
            "다운로드"
        }
    }
}

/// 배치(한 번의 전송 요청 묶음) 상태입니다.
public enum TransferBatchState: String, Codable, Sendable {
    case waiting
    case scanning
    case asking
    case running
    case paused
    case offline
    case waitingQuota
    case done
    case failed
    case cancelled

    public var koreanTitle: String {
        switch self {
        case .waiting:
            "대기 중"
        case .scanning:
            "확인 중"
        case .asking:
            "확인 필요"
        case .running:
            "전송 중"
        case .paused:
            "일시정지됨"
        case .offline:
            "오프라인"
        case .waitingQuota:
            "할당량 대기 중"
        case .done:
            "완료"
        case .failed:
            "실패"
        case .cancelled:
            "취소됨"
        }
    }
}

/// 개별 전송 항목 상태입니다.
public enum TransferItemState: String, Codable, Sendable {
    case waiting
    case running
    case paused
    case asking
    case done
    case skipped
    case failed
    case cancelled

    public var koreanTitle: String {
        switch self {
        case .waiting:
            "대기 중"
        case .running:
            "전송 중"
        case .paused:
            "일시정지됨"
        case .asking:
            "확인 필요"
        case .done:
            "완료"
        case .skipped:
            "건너뜀"
        case .failed:
            "실패"
        case .cancelled:
            "취소됨"
        }
    }

    /// 더 이상 자동으로 진행되지 않는 종료 상태인지 여부입니다.
    public var isTerminal: Bool {
        switch self {
        case .done, .skipped, .failed, .cancelled:
            true
        case .waiting, .running, .paused, .asking:
            false
        }
    }
}

/// 항목 실행 우선순위입니다. 값이 클수록 먼저 실행됩니다.
public enum TransferPriority: Int, Codable, Comparable, Sendable {
    case low = 0
    case normal = 1
    case high = 2

    public static func < (lhs: TransferPriority, rhs: TransferPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// 성능 단계입니다. 동시 전송 수와 청크 크기를 결정합니다.
public enum TransferPerfLevel: String, Codable, CaseIterable, Sendable {
    case normal
    case fast
    case max

    public var koreanTitle: String {
        switch self {
        case .normal:
            "보통"
        case .fast:
            "빠르게"
        case .max:
            "최대"
        }
    }

    /// 동시에 실행할 수 있는 최대 전송 수입니다.
    public var maxConcurrentTransfers: Int {
        switch self {
        case .normal:
            2
        case .fast:
            4
        case .max:
            8
        }
    }

    /// Drive와 한 번에 주고받는 크기(바이트)입니다. Drive resumable 단위(256KiB)의 배수입니다.
    /// 요청마다 응답을 기다리므로 작을수록 느리고, 동시 전송 수만큼 메모리를 씁니다.
    public var chunkByteCount: Int {
        switch self {
        case .normal:
            2 * 1_024 * 1_024
        case .fast, .max:
            4 * 1_024 * 1_024
        }
    }
}

/// 대상에 같은 이름이 있을 때의 처리 정책입니다.
public enum TransferConflictPolicy: String, Codable, CaseIterable, Sendable {
    case replace
    case skip
    case keepBoth

    public var koreanTitle: String {
        switch self {
        case .replace:
            "덮어쓰기"
        case .skip:
            "건너뛰기"
        case .keepBoth:
            "둘 다 유지"
        }
    }
}

/// 이름·크기가 같고 수정일만 다른 파일의 처리 정책입니다.
public enum TransferDateOnlyPolicy: String, Codable, CaseIterable, Sendable {
    case ask
    case compare
    case same

    public var koreanTitle: String {
        switch self {
        case .ask:
            "묻기"
        case .compare:
            "내용 비교"
        case .same:
            "같은 파일로 보기"
        }
    }
}

/// 전송 항목 하나입니다.
///
/// `sourceReference`와 `destinationReference`는 로컬 경로 또는 Drive 파일 ID 같은
/// 불투명 참조입니다. UI, 로그, 오류 메시지에 절대 노출하지 마세요.
public struct TransferItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var batchID: String
    public var direction: TransferDirection
    /// 대상 이름입니다. 항상 Unicode NFC로 정규화됩니다.
    public var name: String
    /// 배치 루트 기준 상대 경로입니다. NFC로 정규화됩니다.
    public var relativePath: String
    public var isDirectory: Bool
    /// 불투명 원본 참조(로컬 경로 또는 Drive 파일 ID). 노출 금지.
    public var sourceReference: String
    /// 불투명 대상 참조(로컬 경로 또는 기존 Drive 파일 ID). 노출 금지.
    public var destinationReference: String
    /// 업로드 대상 Drive 폴더 ID입니다. 노출 금지.
    public var destinationParentID: String?
    /// 평문 기준 전체 바이트 수입니다.
    public var totalBytes: Int64
    /// 암호문 바이트 수입니다. 아직 모르면 `nil`입니다.
    public var cipherBytes: Int64?
    /// 평문 기준 전송 완료 바이트 수입니다.
    public var transferredBytes: Int64
    public var state: TransferItemState
    public var priority: TransferPriority
    public var attemptCount: Int
    public var resolvedConflictPolicy: TransferConflictPolicy?
    /// 사용자에게 보여 줄 한국어 오류 메시지입니다. 민감정보를 담지 않습니다.
    public var errorMessage: String?
    public var md5Checksum: String?
    public var modifiedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date
    public var completedAt: Date?

    public init(
        id: String = UUID().uuidString,
        batchID: String,
        direction: TransferDirection,
        name: String,
        relativePath: String? = nil,
        isDirectory: Bool = false,
        sourceReference: String = "",
        destinationReference: String = "",
        destinationParentID: String? = nil,
        totalBytes: Int64 = 0,
        cipherBytes: Int64? = nil,
        transferredBytes: Int64 = 0,
        state: TransferItemState = .waiting,
        priority: TransferPriority = .normal,
        attemptCount: Int = 0,
        resolvedConflictPolicy: TransferConflictPolicy? = nil,
        errorMessage: String? = nil,
        md5Checksum: String? = nil,
        modifiedAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        completedAt: Date? = nil
    ) {
        let normalizer = VaultNameNormalizer()
        self.id = id
        self.batchID = batchID
        self.direction = direction
        self.name = normalizer.normalizedName(name)
        self.relativePath = normalizer.normalizedName(relativePath ?? name)
        self.isDirectory = isDirectory
        self.sourceReference = sourceReference
        self.destinationReference = destinationReference
        self.destinationParentID = destinationParentID
        self.totalBytes = max(0, totalBytes)
        self.cipherBytes = cipherBytes
        self.transferredBytes = max(0, transferredBytes)
        self.state = state
        self.priority = priority
        self.attemptCount = attemptCount
        self.resolvedConflictPolicy = resolvedConflictPolicy
        self.errorMessage = errorMessage
        self.md5Checksum = md5Checksum
        self.modifiedAt = modifiedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.completedAt = completedAt
    }

    /// 0...1 진행률입니다.
    public var progress: Double {
        guard totalBytes > 0 else {
            return state == .done ? 1 : 0
        }
        return min(1, max(0, Double(transferredBytes) / Double(totalBytes)))
    }
}

/// 한 번의 전송 요청 묶음입니다.
public struct TransferBatch: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var direction: TransferDirection
    public var title: String
    public var state: TransferBatchState
    public var items: [TransferItem]
    public var conflictPolicy: TransferConflictPolicy?
    public var dateOnlyPolicy: TransferDateOnlyPolicy
    public var createdAt: Date
    /// 내려받거나 올린 폴더의 표시 이름입니다. (예: `나의 iPhone › CloudVault`)
    public var destinationDisplay: String?
    /// 그 폴더를 여는 경로입니다. 내려받기는 앱 문서 폴더 안이면 상대 경로이고, 올리기는 보관함 경로입니다.
    /// 화면이나 로그에 노출하지 마세요.
    public var destinationPath: String?

    public init(
        id: String = UUID().uuidString,
        direction: TransferDirection,
        title: String,
        state: TransferBatchState = .waiting,
        items: [TransferItem] = [],
        conflictPolicy: TransferConflictPolicy? = nil,
        dateOnlyPolicy: TransferDateOnlyPolicy = .ask,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.direction = direction
        self.title = title
        self.state = state
        self.items = items
        self.conflictPolicy = conflictPolicy
        self.dateOnlyPolicy = dateOnlyPolicy
        self.createdAt = createdAt
    }

    public var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.totalBytes }
    }

    public var transferredBytes: Int64 {
        items.reduce(0) { $0 + ($1.totalBytes > 0 ? min($1.transferredBytes, $1.totalBytes) : $1.transferredBytes) }
    }

    /// 0...1 진행률입니다.
    public var progress: Double {
        guard totalBytes > 0 else {
            return state == .done ? 1 : 0
        }
        return min(1, max(0, Double(transferredBytes) / Double(totalBytes)))
    }

    /// 현재 전송 중인 항목입니다. 상세 표시는 최대 32개까지만 합니다.
    public var activeItems: [TransferItem] {
        Array(items.filter { $0.state == .running }.prefix(32))
    }

    /// 올린 보관함 폴더의 경로입니다. 0.2.31까지의 기록에는 경로가 없어 표시 이름에서 되돌립니다.
    public var uploadFolderPath: String? {
        guard direction == .upload else {
            return nil
        }
        return destinationPath ?? destinationDisplay.map { display in
            "/" + display.components(separatedBy: " › ").dropFirst().joined(separator: "/")
        }
    }

    public var completedCount: Int {
        items.count(where: { $0.state == .done })
    }

    public var failedCount: Int {
        items.count(where: { $0.state == .failed })
    }
}

/// 전송 큐 전체의 영속 스냅샷입니다.
public struct TransferQueueSnapshot: Codable, Equatable, Sendable {
    public var batches: [TransferBatch]
    public var perfLevel: TransferPerfLevel
    public var uploadLimitBytesPerSecond: Int64?
    public var downloadLimitBytesPerSecond: Int64?
    public var isPaused: Bool

    public init(
        batches: [TransferBatch] = [],
        perfLevel: TransferPerfLevel = .normal,
        uploadLimitBytesPerSecond: Int64? = nil,
        downloadLimitBytesPerSecond: Int64? = nil,
        isPaused: Bool = false
    ) {
        self.batches = batches
        self.perfLevel = perfLevel
        self.uploadLimitBytesPerSecond = uploadLimitBytesPerSecond
        self.downloadLimitBytesPerSecond = downloadLimitBytesPerSecond
        self.isPaused = isPaused
    }

    /// 사용자가 손대지 않아도 이어지는 묶음입니다. 멈췄거나 확인을 기다리는 묶음은 뺍니다.
    public var movingBatches: [TransferBatch] {
        batches.filter { [.waiting, .running, .offline, .waitingQuota].contains($0.state) }
    }
}

/// 전송 통계입니다. 바이트 수는 완료된 항목 기준입니다.
public struct TransferStatistics: Equatable, Sendable {
    public var completedCount: Int
    public var failedCount: Int
    public var skippedCount: Int
    public var cancelledCount: Int
    public var uploadedBytes: Int64
    public var downloadedBytes: Int64

    public init(
        completedCount: Int = 0,
        failedCount: Int = 0,
        skippedCount: Int = 0,
        cancelledCount: Int = 0,
        uploadedBytes: Int64 = 0,
        downloadedBytes: Int64 = 0
    ) {
        self.completedCount = completedCount
        self.failedCount = failedCount
        self.skippedCount = skippedCount
        self.cancelledCount = cancelledCount
        self.uploadedBytes = uploadedBytes
        self.downloadedBytes = downloadedBytes
    }
}

/// 전송 실패 분류입니다. 메시지는 한국어로, 민감정보를 담지 않습니다.
public enum TransferFailure: Error, Equatable, Sendable, LocalizedError {
    /// 네트워크 끊김. 자동 재시도합니다.
    case offline
    /// Drive 할당량 초과. 대기 후 자동 재개합니다.
    case quota(retryAfterSeconds: TimeInterval?)
    /// 일시적 오류. 백오프 후 최대 시도 횟수까지 재시도합니다.
    case retryable(message: String)
    /// 재시도해도 해결되지 않는 오류입니다.
    case fatal(message: String)

    public init(driveError: DriveError) {
        let message = driveError.errorDescription ?? "Google Drive 요청을 처리하지 못했습니다."
        switch driveError {
        case .networkUnavailable:
            self = .offline
        case .connectionInterrupted, .transportFailed:
            self = .retryable(message: message)
        case let .rateLimited(retryAfterSeconds):
            self = .quota(retryAfterSeconds: retryAfterSeconds)
        case .serverError:
            self = .retryable(message: message)
        default:
            self = .fatal(message: message)
        }
    }

    /// 사용자에게 보여 줄 한국어 메시지입니다.
    public var koreanMessage: String {
        switch self {
        case .offline:
            "네트워크에 연결할 수 없습니다. 연결 상태를 확인해 주세요."
        case .quota:
            "Google Drive 요청이 너무 많습니다. 잠시 후 다시 시도해 주세요."
        case let .retryable(message), let .fatal(message):
            message
        }
    }

    public var errorDescription: String? {
        koreanMessage
    }
}

/// 전송을 시작할 때 엔진이 실행기에 넘기는 속도 설정입니다.
public struct TransferPace: Sendable {
    public var rateGate: TransferRateLimitGate?
    public var chunkByteCount: Int

    public init(
        rateGate: TransferRateLimitGate? = nil,
        chunkByteCount: Int = TransferPerfLevel.normal.chunkByteCount
    ) {
        self.rateGate = rateGate
        self.chunkByteCount = chunkByteCount
    }
}

/// 항목 하나를 실제로 전송하는 실행기입니다.
///
/// `progress`에는 평문 기준 누적 전송 바이트를 전달합니다.
/// 일시정지/취소는 Task 취소로 전파되므로 `CancellationError`를 그대로 던져야 합니다.
public protocol TransferExecuting: Sendable {
    func transfer(item: TransferItem, progress: @escaping @Sendable (Int64) async -> Void) async throws
    /// 성능 단계와 속도 제한을 지키며 전송합니다.
    func transfer(
        item: TransferItem,
        pace: TransferPace,
        progress: @escaping @Sendable (Int64) async -> Void
    ) async throws
}

public extension TransferExecuting {
    func transfer(
        item: TransferItem,
        pace _: TransferPace,
        progress: @escaping @Sendable (Int64) async -> Void
    ) async throws {
        try await transfer(item: item, progress: progress)
    }
}

/// 전송 큐 스냅샷 영속 저장소입니다.
public protocol TransferQueueStoring: Sendable {
    func load() async throws -> TransferQueueSnapshot?
    func save(_ snapshot: TransferQueueSnapshot) async throws
}
