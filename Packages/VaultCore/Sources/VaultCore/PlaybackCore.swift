import Foundation

// MARK: - 이어보기 위치

/// 항목별 재생 이어보기 위치를 보관합니다.
///
/// 5초 미만 위치와 끝에서 10초 이내 위치는 저장하지 않고 기존 기록도
/// 지웁니다(처음부터 다시 보거나 다 본 것으로 취급).
public struct PlaybackResumeStore: Codable, Equatable, Sendable {
    /// 이 시간보다 앞 위치는 이어보기로 저장하지 않습니다.
    public static let minimumResumePosition: Double = 5
    /// 끝에서 이 시간 이내면 다 본 것으로 보고 기록을 지웁니다.
    public static let endThreshold: Double = 10

    public private(set) var positions: [String: Double]

    public init() {
        positions = [:]
    }

    public mutating func save(itemID: String, position: Double, duration: Double) {
        guard position.isFinite, duration.isFinite, duration > 0,
              position >= Self.minimumResumePosition,
              duration - position > Self.endThreshold
        else {
            positions[itemID] = nil
            return
        }
        positions[itemID] = position
    }

    /// 이어볼 위치입니다. 기록이 없거나 지금 길이에 비춰 유효하지 않으면 `nil`입니다.
    public func resumePosition(itemID: String, duration: Double) -> Double? {
        guard let position = positions[itemID],
              position.isFinite, duration.isFinite, duration > 0,
              position >= Self.minimumResumePosition,
              duration - position > Self.endThreshold
        else {
            return nil
        }
        return position
    }

    public mutating func clear(itemID: String) {
        positions[itemID] = nil
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decoded(from data: Data) throws -> PlaybackResumeStore {
        try JSONDecoder().decode(PlaybackResumeStore.self, from: data)
    }
}

// MARK: - 재생 설정

/// 동영상이 끝났을 때 할 일입니다.
public enum PlaybackEndBehavior: String, CaseIterable, Codable, Equatable, Sendable {
    case stop
    case repeatOne
    case playNext

    public var koreanTitle: String {
        switch self {
        case .stop: "한 번 재생하고 멈춤"
        case .repeatOne: "이 영상 반복"
        case .playNext: "폴더의 다음 영상 이어서 재생"
        }
    }
}

/// 동영상을 화면에 맞추는 방법입니다.
public enum VideoScaleMode: String, CaseIterable, Codable, Equatable, Sendable {
    /// 영상 전체가 보이게 맞춥니다.
    case fit
    /// 빈 곳이 없게 화면을 채우고 넘치는 곳은 자릅니다.
    case fill

    public var koreanTitle: String {
        switch self {
        case .fit: "화면에 맞춤"
        case .fill: "화면 채움"
        }
    }
}

/// 자막 글자 크기입니다. VLC 화면의 자막에만 듣습니다.
public enum SubtitleSize: String, CaseIterable, Codable, Equatable, Sendable {
    case verySmall
    case small
    case normal
    case large

    public var koreanTitle: String {
        switch self {
        case .verySmall: "아주 작게"
        case .small: "작게"
        case .normal: "보통"
        case .large: "크게"
        }
    }

    /// 화면 높이를 이 수로 나눈 것이 글자 크기입니다. 클수록 글자가 작습니다(VLC 기본값 16).
    public var relativeSize: Int {
        switch self {
        case .verySmall: 32
        case .small: 22
        case .normal: 16
        case .large: 12
        }
    }
}

/// 재생 속도·자막·오디오 트랙 선택입니다.
public struct PlaybackPreferences: Codable, Equatable, Sendable {
    /// 지원하는 재생 속도 목록입니다.
    public static let supportedRates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    public private(set) var rate: Double
    public var subtitleTrackID: String?
    public var audioTrackID: String?
    public var endBehavior: PlaybackEndBehavior
    public var scaleMode: VideoScaleMode
    public var subtitleSize: SubtitleSize
    /// 재생 중에 앱을 나가면 화면 속 화면(PiP)으로 저절로 넘어갈지 여부입니다. 끄면 소리만 이어집니다.
    public var backgroundPictureInPicture: Bool

    public init(
        rate: Double = 1,
        subtitleTrackID: String? = nil,
        audioTrackID: String? = nil,
        endBehavior: PlaybackEndBehavior = .stop,
        scaleMode: VideoScaleMode = .fit,
        subtitleSize: SubtitleSize = .normal,
        backgroundPictureInPicture: Bool = true
    ) {
        self.rate = Self.snappedRate(rate)
        self.subtitleTrackID = subtitleTrackID
        self.audioTrackID = audioTrackID
        self.endBehavior = endBehavior
        self.scaleMode = scaleMode
        self.subtitleSize = subtitleSize
        self.backgroundPictureInPicture = backgroundPictureInPicture
    }

    /// 지원 목록 중 가장 가까운 속도로 맞춥니다. 동률이면 느린 쪽을 고릅니다.
    public mutating func setRate(_ newRate: Double) {
        guard newRate.isFinite else { return }
        rate = Self.snappedRate(newRate)
    }

    private static func snappedRate(_ candidate: Double) -> Double {
        guard candidate.isFinite else { return 1 }
        var best = supportedRates[0]
        for supported in supportedRates where abs(supported - candidate) < abs(best - candidate) {
            best = supported
        }
        return best
    }

    private enum CodingKeys: String, CodingKey {
        case rate
        case subtitleTrackID
        case audioTrackID
        case endBehavior
        case scaleMode
        case subtitleSize
        case backgroundPictureInPicture
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 저장된 값이 목록 밖이어도 읽을 때 가장 가까운 지원 속도로 맞춥니다.
        rate = try Self.snappedRate(container.decodeIfPresent(Double.self, forKey: .rate) ?? 1)
        subtitleTrackID = try container.decodeIfPresent(String.self, forKey: .subtitleTrackID)
        audioTrackID = try container.decodeIfPresent(String.self, forKey: .audioTrackID)
        // 예전에 저장한 값에는 없으므로 기본값으로 읽습니다.
        endBehavior = try container.decodeIfPresent(PlaybackEndBehavior.self, forKey: .endBehavior) ?? .stop
        scaleMode = try container.decodeIfPresent(VideoScaleMode.self, forKey: .scaleMode) ?? .fit
        subtitleSize = try container.decodeIfPresent(SubtitleSize.self, forKey: .subtitleSize) ?? .normal
        backgroundPictureInPicture = try container.decodeIfPresent(Bool.self, forKey: .backgroundPictureInPicture) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rate, forKey: .rate)
        try container.encodeIfPresent(subtitleTrackID, forKey: .subtitleTrackID)
        try container.encodeIfPresent(audioTrackID, forKey: .audioTrackID)
        try container.encode(endBehavior, forKey: .endBehavior)
        try container.encode(scaleMode, forKey: .scaleMode)
        try container.encode(subtitleSize, forKey: .subtitleSize)
        try container.encode(backgroundPictureInPicture, forKey: .backgroundPictureInPicture)
    }
}

// MARK: - 재생 시작 재시도

/// 재생을 시작하다 실패했을 때 다음에 할 일입니다.
public enum PlaybackStartRetryAction: Equatable, Sendable {
    /// 잠깐 기다렸다가 다시 시도합니다.
    case retry(after: TimeInterval)
    /// 더 시도하지 않고 사용자에게 알립니다.
    case reportFailure
    /// 취소된 것이므로 알리지 않고 그만둡니다.
    case giveUpSilently
}

/// 동영상의 첫 읽기가 실패했을 때 몇 번 더 시도할지 정합니다.
///
/// 스트림을 연 직후의 첫 읽기는 잠깐 실패할 수 있어, 곧바로 "재생하지 못했어요"를 띄우지 않고
/// 두 번 더 시도합니다. 취소는 실패로 세지 않습니다.
public struct PlaybackStartRetry: Equatable, Sendable {
    public static let maximumAttempts = 3

    public private(set) var failedAttempts = 0

    public init() {}

    public mutating func recordFailure(domain: String, code: Int) -> PlaybackStartRetryAction {
        // NSURLErrorCancelled: 다른 영상으로 넘어가며 읽기를 그만둔 것입니다.
        if domain == "NSURLErrorDomain", code == -999 {
            return .giveUpSilently
        }
        failedAttempts += 1
        guard failedAttempts < Self.maximumAttempts else {
            return .reportFailure
        }
        return .retry(after: failedAttempts == 1 ? 0.35 : 0.8)
    }
}

/// 재생하려는데 데이터가 오지 않아 멈춰 있는지 봅니다. 1초에 한 번 부릅니다.
///
/// 시스템 플레이어는 스트림이 끊겨도 오류를 알리지 않고 계속 기다릴 때가 있습니다(1.0.20, 기기에서 확인).
/// 느린 회선은 받은 구간이 늘어나므로 멈춘 것으로 치지 않습니다. 시각 대신 횟수를 세어 앱이 잠든 시간은 빠집니다.
public struct PlaybackStallDetector: Equatable, Sendable {
    public static let maximumIdleChecks = 45

    private var idleChecks = 0
    private var loadedEnd: TimeInterval = 0

    public init() {}

    /// `loadedEnd`는 지금 위치에서 이어 받은 구간의 끝(초)입니다.
    public mutating func isStuck(isWaiting: Bool, loadedEnd: TimeInterval) -> Bool {
        guard isWaiting, loadedEnd == self.loadedEnd else {
            self.loadedEnd = loadedEnd
            idleChecks = 0
            return false
        }
        idleChecks += 1
        guard idleChecks >= Self.maximumIdleChecks else {
            return false
        }
        idleChecks = 0
        return true
    }
}

// MARK: - 갤러리 탐색

/// 사진 갤러리에서 현재 위치와 앞뒤 이동을 관리합니다.
public struct GalleryNavigationState: Equatable, Sendable {
    public let itemIDs: [String]
    public private(set) var index: Int

    /// 시작 인덱스는 유효 범위로 잘립니다. 빈 목록이면 인덱스는 0입니다.
    public init(itemIDs: [String], startingAt index: Int = 0) {
        self.itemIDs = itemIDs
        if itemIDs.isEmpty {
            self.index = 0
        } else {
            self.index = min(max(0, index), itemIDs.count - 1)
        }
    }

    /// 특정 항목에서 시작합니다. 목록에 없으면 첫 항목에서 시작합니다.
    public init(itemIDs: [String], startingAtID id: String?) {
        let start = id.flatMap { itemIDs.firstIndex(of: $0) } ?? 0
        self.init(itemIDs: itemIDs, startingAt: start)
    }

    public var currentID: String? {
        guard itemIDs.indices.contains(index) else { return nil }
        return itemIDs[index]
    }

    public var canGoNext: Bool {
        index + 1 < itemIDs.count
    }

    public var canGoPrevious: Bool {
        index > 0 && !itemIDs.isEmpty
    }

    /// 다음 항목으로 이동하면 `true`, 끝이라 못 움직이면 `false`입니다.
    @discardableResult
    public mutating func goNext() -> Bool {
        guard canGoNext else { return false }
        index += 1
        return true
    }

    @discardableResult
    public mutating func goPrevious() -> Bool {
        guard canGoPrevious else { return false }
        index -= 1
        return true
    }

    /// 항목 ID로 바로 이동합니다. 목록에 없으면 `false`이고 위치는 그대로입니다.
    @discardableResult
    public mutating func goTo(id: String) -> Bool {
        guard let target = itemIDs.firstIndex(of: id) else { return false }
        index = target
        return true
    }
}

// MARK: - 재생 캐시 정책

/// 재생(다운로드) 캐시 용량 선택지입니다(PRD 5.10: 5/10/20/50GB/무제한).
public enum PlaybackCacheCapacity: CaseIterable, Codable, Equatable, Hashable, Sendable {
    case gigabytes5
    case gigabytes10
    case gigabytes20
    case gigabytes50
    case unlimited

    /// 바이트 단위 상한입니다. 무제한이면 `nil`입니다(1GB = 1024³바이트).
    public var byteCount: Int64? {
        switch self {
        case .gigabytes5:
            5 * 1_024 * 1_024 * 1_024
        case .gigabytes10:
            10 * 1_024 * 1_024 * 1_024
        case .gigabytes20:
            20 * 1_024 * 1_024 * 1_024
        case .gigabytes50:
            50 * 1_024 * 1_024 * 1_024
        case .unlimited:
            nil
        }
    }

    public var koreanTitle: String {
        switch self {
        case .gigabytes5:
            "5GB"
        case .gigabytes10:
            "10GB"
        case .gigabytes20:
            "20GB"
        case .gigabytes50:
            "50GB"
        case .unlimited:
            "무제한"
        }
    }
}

/// 재생 캐시 만료 기간 선택지입니다(PRD 5.10: 1시간/1일/7일).
public enum PlaybackCacheExpiry: CaseIterable, Codable, Equatable, Hashable, Sendable {
    case hour
    case day
    case week

    public var timeInterval: TimeInterval {
        switch self {
        case .hour:
            3_600
        case .day:
            86_400
        case .week:
            604_800
        }
    }

    public var koreanTitle: String {
        switch self {
        case .hour:
            "1시간"
        case .day:
            "1일"
        case .week:
            "7일"
        }
    }
}

/// 재생 캐시 항목 하나의 메타데이터입니다.
public struct PlaybackCacheEntry: Codable, Equatable, Sendable {
    public var itemID: String
    public var byteCount: Int64
    public var lastAccessAt: Date

    public init(itemID: String, byteCount: Int64, lastAccessAt: Date) {
        self.itemID = itemID
        self.byteCount = byteCount
        self.lastAccessAt = lastAccessAt
    }
}

/// 재생 캐시 축출 정책입니다. 만료된 항목을 먼저, 그다음 용량 초과분을
/// 오래된 순(LRU)으로 축출합니다.
public enum PlaybackCachePolicy {
    /// 축출할 항목들을 축출 순서대로 돌려줍니다.
    public static func entriesToEvict(
        entries: [PlaybackCacheEntry],
        capacity: PlaybackCacheCapacity,
        expiry: PlaybackCacheExpiry,
        now: Date
    ) -> [PlaybackCacheEntry] {
        let expiryCutoff = now.addingTimeInterval(-expiry.timeInterval)
        let lruOrder = entries.indices.sorted { lhs, rhs in
            if entries[lhs].lastAccessAt != entries[rhs].lastAccessAt {
                return entries[lhs].lastAccessAt < entries[rhs].lastAccessAt
            }
            return entries[lhs].itemID < entries[rhs].itemID
        }

        var evictedIndices = Set<Int>()
        var evicted: [PlaybackCacheEntry] = []

        // 1) 만료된 항목 먼저 축출합니다(마지막 접근이 만료 기준 시각 이하).
        for index in lruOrder where entries[index].lastAccessAt <= expiryCutoff {
            evictedIndices.insert(index)
            evicted.append(entries[index])
        }

        // 2) 남은 항목이 용량을 넘으면 오래된 순으로 축출합니다.
        if let capacityByteCount = capacity.byteCount {
            var remainingByteCount = entries.indices
                .filter { !evictedIndices.contains($0) }
                .reduce(Int64(0)) { $0 + max(0, entries[$1].byteCount) }
            for index in lruOrder where !evictedIndices.contains(index) {
                if remainingByteCount <= capacityByteCount {
                    break
                }
                remainingByteCount -= max(0, entries[index].byteCount)
                evictedIndices.insert(index)
                evicted.append(entries[index])
            }
        }

        return evicted
    }
}
