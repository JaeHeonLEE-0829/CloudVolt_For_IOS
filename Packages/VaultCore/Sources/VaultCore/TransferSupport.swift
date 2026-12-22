import Foundation

/// JSON 파일 기반 전송 큐 저장소입니다. 쓰기는 원자적으로 수행됩니다.
public struct JSONTransferQueueStore: TransferQueueStoring {
    public let fileURL: URL
    private let documentsPath: String?
    private let onDamaged: @Sendable () -> Void

    /// - Parameters:
    ///   - documentsPath: 앱 문서 폴더입니다. 주면 그 안에 받는 파일의 위치를 상대 경로로 저장합니다.
    ///   - onDamaged: 저장된 큐가 깨져 빈 큐로 시작할 때 부릅니다.
    public init(
        fileURL: URL,
        documentsPath: String? = nil,
        onDamaged: @escaping @Sendable () -> Void = {}
    ) {
        self.fileURL = fileURL
        self.documentsPath = documentsPath
        self.onDamaged = onDamaged
    }

    public func load() async throws -> TransferQueueSnapshot? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else {
            return nil
        }
        do {
            return try mappingDownloadPaths(
                of: JSONDecoder().decode(TransferQueueSnapshot.self, from: data),
                with: { DocumentsRelativePath.resolved($0, documentsPath: $1) }
            )
        } catch {
            // 옛 큐를 되살리면 이미 올린 파일을 또 올릴 수 있어, 깨진 것은 옆에 두고 새로 시작합니다.
            let damagedURL = fileURL.appendingPathExtension("damaged")
            try? FileManager.default.removeItem(at: damagedURL)
            try FileManager.default.moveItem(at: fileURL, to: damagedURL)
            onDamaged()
            return nil
        }
    }

    public func save(_ snapshot: TransferQueueSnapshot) async throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(mappingDownloadPaths(
            of: snapshot,
            with: { DocumentsRelativePath.stored($0, documentsPath: $1) }
        ))
        try data.write(to: fileURL, options: [.atomic])
    }

    private func mappingDownloadPaths(
        of snapshot: TransferQueueSnapshot,
        with transform: (String, String) -> String
    ) -> TransferQueueSnapshot {
        guard let documentsPath else {
            return snapshot
        }
        var snapshot = snapshot
        for batchIndex in snapshot.batches.indices {
            for itemIndex in snapshot.batches[batchIndex].items.indices {
                let item = snapshot.batches[batchIndex].items[itemIndex]
                guard item.direction == .download, !item.destinationReference.isEmpty else {
                    continue
                }
                snapshot.batches[batchIndex].items[itemIndex].destinationReference =
                    transform(item.destinationReference, documentsPath)
            }
        }
        return snapshot
    }
}

/// 앱 문서 폴더 안의 경로를 상대 경로로 남기고 되돌립니다.
///
/// 앱을 업데이트하면 문서 폴더의 절대 경로가 바뀌어, 저장해 둔 절대 경로로는 파일을 찾지 못합니다.
public enum DocumentsRelativePath {
    /// 문서 폴더 밖이면 받은 경로를 그대로 돌려줍니다.
    public static func stored(_ path: String, documentsPath: String) -> String {
        VaultDownloadPlanner.location(of: path, documentsPath: documentsPath).path
    }

    /// 상대 경로와, 업데이트 전에 절대 경로로 남긴 기록을 지금 문서 폴더 기준으로 풉니다.
    public static func resolved(
        _ path: String,
        documentsPath: String,
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> String {
        guard path.hasPrefix("/") else {
            return path.isEmpty ? documentsPath : documentsPath + "/" + path
        }
        let container = "^(/private)?/var/mobile/Containers/Data/Application/[0-9A-Fa-f-]{36}/Documents/"
        // 다른 앱의 폴더에 받은 것일 수 있어, 원래 폴더가 없고 옮겨 온 폴더가 있을 때만 바꿉니다.
        guard let prefix = path.range(of: container, options: .regularExpression),
              !exists((path as NSString).deletingLastPathComponent)
        else {
            return path
        }
        let moved = documentsPath + "/" + path[prefix.upperBound...]
        return exists((moved as NSString).deletingLastPathComponent) ? moved : path
    }
}

/// 지수이동평균(EMA) 기반 속도·ETA 추정기입니다.
public struct TransferETAEstimator: Sendable {
    private let alpha: Double
    private var lastBytes: Int64?
    private var lastDate: Date?
    private var emaSpeed: Double?

    public init(alpha: Double = 0.2) {
        self.alpha = min(1, max(0, alpha))
    }

    /// 누적 전송 바이트를 기록합니다.
    ///
    /// 여러 파일이 조각을 잇따라 끝내면 순간 속도가 튀므로 1초 넘게 모아서 잽니다.
    public mutating func record(transferredBytes: Int64, at date: Date) {
        let elapsed = lastDate.map { date.timeIntervalSince($0) } ?? 1
        guard elapsed >= 1 || elapsed < 0 else {
            return
        }
        let delta = transferredBytes - (lastBytes ?? transferredBytes)
        lastBytes = transferredBytes
        lastDate = date
        guard elapsed > 0, delta > 0 else {
            return
        }
        let instantaneous = Double(delta) / elapsed
        if let emaSpeed {
            self.emaSpeed = alpha * instantaneous + (1 - alpha) * emaSpeed
        } else {
            emaSpeed = instantaneous
        }
    }

    /// EMA 속도(바이트/초)입니다. 아직 측정값이 없으면 `nil`입니다.
    public var speedBytesPerSecond: Double? {
        emaSpeed
    }

    /// 남은 바이트 기준 예상 소요 시간(초)입니다.
    public func etaSeconds(remainingBytes: Int64) -> TimeInterval? {
        guard remainingBytes > 0 else {
            return 0
        }
        guard let emaSpeed, emaSpeed > 0 else {
            return nil
        }
        return Double(remainingBytes) / emaSpeed
    }
}

/// 토큰 버킷 속도 제한기입니다. 버스트는 1초분까지 허용합니다.
public struct TransferRateLimiter: Sendable {
    public private(set) var bytesPerSecond: Int64?
    private var tokens: Double
    private var lastRefill: Date?

    public init(bytesPerSecond: Int64?) {
        self.bytesPerSecond = bytesPerSecond
        tokens = Double(max(0, bytesPerSecond ?? 0))
    }

    /// `bytes`만큼 예약하고, 보내기 전에 기다려야 할 시간(초)을 돌려줍니다.
    ///
    /// 상한이 없으면 항상 0입니다. 예약은 토큰 잔고를 음수로 만들 수 있어
    /// 동시 호출이 순서대로 줄을 섭니다.
    public mutating func reserve(bytes: Int, now: Date) -> TimeInterval {
        guard let bytesPerSecond, bytesPerSecond > 0, bytes > 0 else {
            return 0
        }
        let rate = Double(bytesPerSecond)
        if let lastRefill {
            let elapsed = max(0, now.timeIntervalSince(lastRefill))
            tokens = min(rate, tokens + elapsed * rate)
        }
        lastRefill = now
        tokens -= Double(bytes)
        guard tokens < 0 else {
            return 0
        }
        return -tokens / rate
    }
}

/// 속도 제한을 실제로 대기시키는 게이트입니다. 방향별로 하나씩 공유합니다.
public actor TransferRateLimitGate {
    private var limiter: TransferRateLimiter
    private let clock: any BrowserClock
    private let sleeper: @Sendable (TimeInterval) async -> Void

    public init(
        bytesPerSecond: Int64? = nil,
        clock: any BrowserClock = SystemBrowserClock(),
        sleeper: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        limiter = TransferRateLimiter(bytesPerSecond: bytesPerSecond)
        self.clock = clock
        self.sleeper = sleeper
    }

    /// `bytes`를 보내기 전에 필요한 만큼 대기합니다.
    public func acquire(bytes: Int) async {
        let wait = limiter.reserve(bytes: bytes, now: clock.now())
        if wait > 0 {
            await sleeper(wait)
        }
    }

    /// 상한을 바꿉니다. 토큰 버킷은 새 상한 기준으로 초기화됩니다.
    public func setLimit(_ bytesPerSecond: Int64?) {
        limiter = TransferRateLimiter(bytesPerSecond: bytesPerSecond)
    }
}

/// 지수 백오프 + 지터 재시도 정책입니다.
public struct TransferBackoffPolicy: Equatable, Sendable {
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    /// 최초 시도를 포함한 최대 시도 횟수입니다.
    public var maxAttempts: Int

    public init(baseDelay: TimeInterval = 1, maxDelay: TimeInterval = 60, maxAttempts: Int = 5) {
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.maxAttempts = maxAttempts
    }

    public static let `default` = TransferBackoffPolicy()

    /// `attempt`번째 시도(1부터)가 실패한 뒤 기다릴 시간(초)입니다.
    ///
    /// 지터는 지수 지연의 0.75~1.25배 범위에서 적용되며
    /// `jitterUnit` 0.5에서 정확히 지수 지연과 같습니다.
    /// 서버가 준 `retryAfter`가 더 크면 그 값을 존중합니다.
    public func delay(attempt: Int, retryAfter: TimeInterval?, jitterUnit: Double) -> TimeInterval {
        let exponent = Double(max(0, attempt - 1))
        let exponential = min(maxDelay, baseDelay * pow(2, exponent))
        let jitter = min(1, max(0, jitterUnit))
        let jittered = min(maxDelay, exponential * (0.75 + 0.5 * jitter))
        return max(jittered, retryAfter ?? 0)
    }
}
