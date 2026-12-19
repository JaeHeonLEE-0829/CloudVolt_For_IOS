import Foundation

// MARK: - 썸네일 렌디션

/// 썸네일 4단계 렌디션입니다(PRD 5.5: 64 / 256 / 512 마스터 / 1024 큰 미리보기).
public enum ThumbnailRenditionSize: Int, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case small = 64
    case medium = 256
    case primary = 512
    case largePreview = 1_024

    /// 긴 변 기준 픽셀 크기입니다.
    public var pixelSize: Int {
        rawValue
    }

    /// 큰 미리보기(1024px) 단계인지 여부입니다. 캐시 점유 상한이 따로 적용됩니다.
    public var isLargePreview: Bool {
        self == .largePreview
    }

    /// 목표 픽셀 크기 이상인 가장 작은 단계를 돌려줍니다. 1024를 넘으면 1024로 고정합니다.
    public static func fitting(targetPixelSize: Int) -> ThumbnailRenditionSize {
        for rendition in allCases where targetPixelSize <= rendition.pixelSize {
            return rendition
        }
        return .largePreview
    }
}

/// 썸네일 캐시 상한 선택지입니다(PRD 5.5: 1/2/4/8GB, 기본 2GB).
public enum ThumbnailCacheCapacity: Int64, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case gigabytes1 = 1
    case gigabytes2 = 2
    case gigabytes4 = 4
    case gigabytes8 = 8

    public static let `default`: ThumbnailCacheCapacity = .gigabytes2

    /// 바이트 단위 상한입니다(1GB = 1024³바이트).
    public var byteCount: Int64 {
        rawValue * 1_024 * 1_024 * 1_024
    }

    public var koreanTitle: String {
        "\(rawValue)GB"
    }
}

// MARK: - 썸네일 LRU 캐시

/// 썸네일 캐시 항목 하나의 메타데이터입니다. 실제 이미지 데이터는 호출 측이 보관합니다.
public struct ThumbnailCacheEntry: Codable, Equatable, Sendable {
    public var itemID: String
    public var rendition: ThumbnailRenditionSize
    public var byteCount: Int64
    public var createdAt: Date
    public var lastAccessAt: Date

    public init(
        itemID: String,
        rendition: ThumbnailRenditionSize,
        byteCount: Int64,
        createdAt: Date,
        lastAccessAt: Date
    ) {
        self.itemID = itemID
        self.rendition = rendition
        self.byteCount = byteCount
        self.createdAt = createdAt
        self.lastAccessAt = lastAccessAt
    }

    /// 캐시 내부 키입니다. 항목 ID와 렌디션 조합으로 유일합니다.
    public var key: String {
        "\(itemID)#\(rendition.rawValue)"
    }
}

/// 썸네일 캐시의 LRU 축출 정책을 담은 값 타입입니다.
///
/// 정책(PRD 5.5):
/// - 전체 사용량은 상한의 90%까지만 유지합니다.
/// - 큰 미리보기(1024px)는 전체 상한의 50%를 넘지 않도록 먼저 축출합니다.
/// - 축출 순서는 마지막 접근 시각이 오래된 순(LRU)입니다.
public struct ThumbnailLRUCache: Sendable {
    public let capacity: ThumbnailCacheCapacity
    public private(set) var entries: [String: ThumbnailCacheEntry]

    public init(capacity: ThumbnailCacheCapacity = .default) {
        self.capacity = capacity
        entries = [:]
    }

    /// 전체 사용 바이트 수입니다.
    public var totalByteCount: Int64 {
        entries.values.reduce(0) { $0 + max(0, $1.byteCount) }
    }

    /// 큰 미리보기 렌디션이 차지하는 바이트 수입니다.
    public var largePreviewByteCount: Int64 {
        entries.values
            .filter(\.rendition.isLargePreview)
            .reduce(0) { $0 + max(0, $1.byteCount) }
    }

    /// 상한 대비 사용 비율(0.0~)입니다.
    public func usageFraction() -> Double {
        guard capacity.byteCount > 0 else { return 0 }
        return Double(totalByteCount) / Double(capacity.byteCount)
    }

    /// 항목을 넣고 정책에 따라 축출된 항목들을 오래된 순으로 돌려줍니다.
    ///
    /// 같은 키의 기존 항목은 교체됩니다. 방금 넣은 항목이라도 단독으로
    /// 상한을 넘으면 축출 대상이 될 수 있습니다(상한을 절대 넘기지 않음).
    @discardableResult
    public mutating func insert(_ entry: ThumbnailCacheEntry) -> [ThumbnailCacheEntry] {
        entries[entry.key] = entry
        var evicted: [ThumbnailCacheEntry] = []

        // 1) 큰 미리보기는 전체 상한의 50% 초과분을 먼저 정리합니다.
        let largePreviewLimit = capacity.byteCount / 2
        while largePreviewByteCount > largePreviewLimit, let victim = oldestEntry(where: { $0.rendition.isLargePreview }) {
            entries[victim.key] = nil
            evicted.append(victim)
        }

        // 2) 전체 사용량을 상한의 90%까지 LRU로 정리합니다.
        let totalLimit = capacity.byteCount * 9 / 10
        while totalByteCount > totalLimit, let victim = oldestEntry(where: { _ in true }) {
            entries[victim.key] = nil
            evicted.append(victim)
        }

        return evicted
    }

    /// 항목 접근을 기록해 LRU 순서를 갱신하고, 갱신된 항목을 돌려줍니다.
    @discardableResult
    public mutating func access(
        itemID: String,
        rendition: ThumbnailRenditionSize,
        at date: Date
    ) -> ThumbnailCacheEntry? {
        let key = "\(itemID)#\(rendition.rawValue)"
        guard var entry = entries[key] else { return nil }
        entry.lastAccessAt = date
        entries[key] = entry
        return entry
    }

    /// 특정 항목의 모든 렌디션을 제거합니다.
    public mutating func remove(itemID: String) {
        entries = entries.filter { $0.value.itemID != itemID }
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    /// 조건을 만족하는 항목 중 마지막 접근이 가장 오래된 항목입니다.
    /// 동률이면 생성 시각, 그다음 키 순서로 결정해 결과를 결정적으로 만듭니다.
    private func oldestEntry(where predicate: (ThumbnailCacheEntry) -> Bool) -> ThumbnailCacheEntry? {
        entries.values
            .filter(predicate)
            .min { lhs, rhs in
                if lhs.lastAccessAt != rhs.lastAccessAt {
                    return lhs.lastAccessAt < rhs.lastAccessAt
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.key < rhs.key
            }
    }
}

// MARK: - 썸네일 요청 큐

/// 썸네일 생성 우선순위입니다. 값이 클수록 먼저 처리합니다.
public enum ThumbnailPriority: Int, Comparable, Codable, Equatable, Hashable, Sendable {
    /// 스크롤을 지나쳐 강등된 요청입니다.
    case demoted = 0
    /// 폴더 나머지 항목의 백그라운드 프리필입니다.
    case prefill = 1
    case normal = 2
    /// 지금 화면에 보이는 행이라 즉시 필요한 요청입니다.
    case wantNow = 3

    public static func < (lhs: ThumbnailPriority, rhs: ThumbnailPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// 썸네일 생성 요청 하나입니다.
public struct ThumbnailRequest: Equatable, Sendable {
    public var itemID: String
    public var rendition: ThumbnailRenditionSize
    public var priority: ThumbnailPriority
    public var enqueuedAt: Date
    /// 지금까지의 시도 횟수입니다(0 = 아직 시도 안 함).
    public var attempt: Int

    public init(
        itemID: String,
        rendition: ThumbnailRenditionSize,
        priority: ThumbnailPriority = .normal,
        enqueuedAt: Date,
        attempt: Int = 0
    ) {
        self.itemID = itemID
        self.rendition = rendition
        self.priority = priority
        self.enqueuedAt = enqueuedAt
        self.attempt = attempt
    }
}

/// 우선순위 기반 썸네일 요청 큐입니다.
///
/// 같은 항목+렌디션 요청이 중복으로 들어오면 하나로 합치고 우선순위는
/// 높은 쪽으로 승격하되, 시도 횟수와 최초 등록 시각은 유지합니다.
public struct ThumbnailRequestQueue: Sendable {
    public private(set) var requests: [ThumbnailRequest]

    public init() {
        requests = []
    }

    public var count: Int {
        requests.count
    }

    public var isEmpty: Bool {
        requests.isEmpty
    }

    public mutating func enqueue(_ request: ThumbnailRequest) {
        if let index = requests.firstIndex(where: {
            $0.itemID == request.itemID && $0.rendition == request.rendition
        }) {
            // 중복 요청은 승격만 하고 시도 횟수·등록 시각은 유지합니다.
            if request.priority > requests[index].priority {
                requests[index].priority = request.priority
            }
        } else {
            requests.append(request)
        }
    }

    /// 화면에 보이는 항목을 최우선으로 올립니다. 없으면 새 요청을 만듭니다.
    public mutating func wantNow(itemID: String, rendition: ThumbnailRenditionSize, at date: Date) {
        enqueue(ThumbnailRequest(
            itemID: itemID,
            rendition: rendition,
            priority: .wantNow,
            enqueuedAt: date
        ))
    }

    /// 스크롤을 지나친 항목의 요청을 모두 가장 낮은 우선순위로 강등합니다.
    public mutating func demote(itemID: String) {
        for index in requests.indices where requests[index].itemID == itemID {
            requests[index].priority = .demoted
        }
    }

    /// 항목의 요청을 모두 취소합니다.
    public mutating func cancel(itemID: String) {
        requests.removeAll { $0.itemID == itemID }
    }

    /// 다음에 처리할 요청을 꺼냅니다(우선순위 내림차순, 등록 시각 오름차순).
    public mutating func next() -> ThumbnailRequest? {
        guard let index = nextIndex() else { return nil }
        return requests.remove(at: index)
    }

    /// 다음에 처리할 요청을 꺼내지 않고 확인합니다.
    public func peek() -> ThumbnailRequest? {
        guard let index = nextIndex() else { return nil }
        return requests[index]
    }

    private func nextIndex() -> Int? {
        requests.indices.min { lhs, rhs in
            let left = requests[lhs]
            let right = requests[rhs]
            if left.priority != right.priority {
                return left.priority > right.priority
            }
            if left.enqueuedAt != right.enqueuedAt {
                return left.enqueuedAt < right.enqueuedAt
            }
            if left.itemID != right.itemID {
                return left.itemID < right.itemID
            }
            return left.rendition.rawValue < right.rendition.rawValue
        }
    }
}

// MARK: - 레이트 리밋 백오프

/// Google API 403/429 레이트 리밋 시 지수 백오프 정책입니다.
public struct ThumbnailBackoffPolicy: Equatable, Sendable {
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval

    public init(baseDelay: TimeInterval = 2, maxDelay: TimeInterval = 300) {
        self.baseDelay = max(0, baseDelay)
        self.maxDelay = max(0, maxDelay)
    }

    /// 시도 횟수에 대한 대기 시간입니다.
    ///
    /// - Parameter attempt: 0부터 세는 실패 횟수입니다(0 = 첫 실패 → 기본 지연).
    /// - Parameter retryAfter: 서버가 알려준 `Retry-After` 초입니다.
    ///   있으면 그 시간보다 짧게 재시도하지 않으며, 최종 값은 상한으로 제한됩니다.
    public func delay(forAttempt attempt: Int, retryAfter: TimeInterval? = nil) -> TimeInterval {
        let exponent = min(max(0, attempt), 30)
        var computed = baseDelay * pow(2.0, Double(exponent))
        if let retryAfter, retryAfter.isFinite {
            computed = max(computed, retryAfter)
        }
        return min(maxDelay, max(0, computed))
    }
}

/// 연속 레이트 리밋 상태와 재요청 가능 시각을 추적합니다.
public struct RateLimitBackoffState: Equatable, Sendable {
    public let policy: ThumbnailBackoffPolicy
    public private(set) var consecutiveRateLimits: Int
    public private(set) var blockedUntil: Date?

    public init(policy: ThumbnailBackoffPolicy = ThumbnailBackoffPolicy()) {
        self.policy = policy
        consecutiveRateLimits = 0
        blockedUntil = nil
    }

    /// 레이트 리밋을 기록하고, 다시 요청할 수 있는 시각을 돌려줍니다.
    @discardableResult
    public mutating func recordRateLimit(now: Date, retryAfter: TimeInterval? = nil) -> Date {
        let delay = policy.delay(forAttempt: consecutiveRateLimits, retryAfter: retryAfter)
        consecutiveRateLimits += 1
        let unblockAt = now.addingTimeInterval(delay)
        // 이미 더 늦게까지 막혀 있으면 기존 차단을 유지합니다.
        if let blockedUntil, blockedUntil > unblockAt {
            return blockedUntil
        }
        blockedUntil = unblockAt
        return unblockAt
    }

    /// 요청이 성공하면 백오프 상태를 초기화합니다.
    public mutating func recordSuccess() {
        consecutiveRateLimits = 0
        blockedUntil = nil
    }

    public func canRequest(now: Date) -> Bool {
        guard let blockedUntil else { return true }
        return now >= blockedUntil
    }
}

// MARK: - 음성 캐시(실패 억제)

/// 썸네일 생성에 실패한 항목을 일정 시간 다시 시도하지 않도록 억제합니다.
public struct NegativeThumbnailCache: Sendable {
    public let ttl: TimeInterval
    private var expiryByItemID: [String: [ThumbnailRenditionSize: Date]]

    public init(ttl: TimeInterval = 3_600) {
        self.ttl = max(0, ttl)
        expiryByItemID = [:]
    }

    public mutating func markFailed(itemID: String, rendition: ThumbnailRenditionSize, now: Date) {
        // 만료된 기록은 넣을 때 함께 정리해 무한히 쌓이지 않게 합니다.
        expiryByItemID = expiryByItemID.compactMapValues { byRendition in
            let alive = byRendition.filter { $0.value > now }
            return alive.isEmpty ? nil : alive
        }
        expiryByItemID[itemID, default: [:]][rendition] = now.addingTimeInterval(ttl)
    }

    public func isSuppressed(itemID: String, rendition: ThumbnailRenditionSize, now: Date) -> Bool {
        guard let expiry = expiryByItemID[itemID]?[rendition] else {
            return false
        }
        return now < expiry
    }

    /// 항목의 모든 렌디션 억제를 해제합니다.
    public mutating func clear(itemID: String) {
        expiryByItemID[itemID] = nil
    }
}

// MARK: - 이미지 썸네일 자격

/// 이미지 썸네일 생성 가능 여부입니다(PRD 5.5: 최대 48MB, 최대 1억 화소).
public enum ImageThumbnailEligibility: Equatable, Hashable, Sendable {
    case eligible
    case tooLargeBytes
    case tooManyPixels
    case unknownDimensions

    /// 썸네일을 만들 수 있는 최대 파일 크기(48MB)입니다.
    public static let maxByteCount: Int64 = 48 * 1_024 * 1_024
    /// 썸네일을 만들 수 있는 최대 화소 수(1억 화소)입니다.
    public static let maxPixelCount: Int64 = 100_000_000

    public var koreanTitle: String {
        switch self {
        case .eligible:
            "썸네일을 만들 수 있어요"
        case .tooLargeBytes:
            "파일이 너무 커서 썸네일을 만들지 않아요"
        case .tooManyPixels:
            "사진 해상도가 너무 커서 썸네일을 만들지 않아요"
        case .unknownDimensions:
            "사진 크기를 알 수 없어 썸네일을 만들지 않아요"
        }
    }

    /// 바이트 초과가 차원 미상보다 먼저 판정됩니다.
    public static func evaluate(
        byteCount: Int64,
        pixelWidth: Int?,
        pixelHeight: Int?
    ) -> ImageThumbnailEligibility {
        if byteCount > maxByteCount {
            return .tooLargeBytes
        }
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else {
            return .unknownDimensions
        }
        if Int64(pixelWidth) * Int64(pixelHeight) > maxPixelCount {
            return .tooManyPixels
        }
        return .eligible
    }
}

// MARK: - 폴더 미리보기 선택

/// 폴더 썸네일 미리보기에 쓸 대표 미디어를 고릅니다.
public enum FolderPreviewSelector {
    /// 폴더의 직속 자식 중 사진·동영상만 이름순으로 최대 `limit`개 돌려줍니다.
    /// 사진·동영상이 없는 음악 폴더는 첫 곡 하나를 돌려줘 앨범 그림을 표지로 씁니다.
    public static func select(
        from items: [VaultBrowserItem],
        folderPath: String,
        limit: Int = 4
    ) -> [VaultBrowserItem] {
        guard limit > 0 else { return [] }
        let folder = VaultPath.normalized(folderPath)
        let files = items
            .filter { VaultPath.parent(of: $0.path) == folder && $0.hasThumbnail }
            .sorted { lhs, rhs in
                let order = lhs.name.localizedStandardCompare(rhs.name)
                if order != .orderedSame {
                    return order == .orderedAscending
                }
                return lhs.id < rhs.id
            }
        let pictures = files.filter { $0.kind != .audio }
        return Array((pictures.isEmpty ? Array(files.prefix(1)) : pictures).prefix(limit))
    }

    /// 폴더에 보여 줄 것이 없으면 하위 폴더를 가까운 것부터 찾아봅니다. 폴더만 든 폴더에도 표지가 생깁니다.
    ///
    /// `children`은 폴더 경로의 직속 항목을 돌려줍니다. 폴더가 아주 많은 보관함에서 오래 걸리지
    /// 않도록 `maximumFolders`개까지만 들여다봅니다.
    public static func selectDeep(
        folderPath: String,
        limit: Int = 4,
        maximumFolders: Int = 12,
        children: @Sendable (String) async -> [VaultBrowserItem]
    ) async -> [VaultBrowserItem] {
        var queue = [VaultPath.normalized(folderPath)]
        var visited = 0
        while !queue.isEmpty, visited < maximumFolders {
            let folder = queue.removeFirst()
            visited += 1
            let items = await children(folder)
            let previews = select(from: items, folderPath: folder, limit: limit)
            if !previews.isEmpty {
                return previews
            }
            queue += items.filter { $0.isDirectory && VaultPath.parent(of: $0.path) == folder }.map(\.path)
        }
        return []
    }
}
