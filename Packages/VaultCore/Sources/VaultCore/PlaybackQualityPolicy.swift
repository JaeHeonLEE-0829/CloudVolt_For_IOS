import Foundation

/// 폴더별 동영상 화질 정책입니다.
///
/// 정책을 정하지 않은 폴더는 가장 가까운 상위 폴더의 정책을 따르고, 상위에도 없으면
/// 앱 기본값(경량 사본 우선: 720p → 480p → 원본)을 씁니다.
public enum FolderQualityPolicy: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    /// 경량 사본이 있으면 더 선명한 사본(720p → 480p)으로 재생합니다.
    case litePriority
    /// 경량 사본이 있어도 원본으로 재생합니다.
    case originalPriority

    /// 화면에 보여 줄 정책 이름입니다.
    public var koreanTitle: String {
        switch self {
        case .litePriority:
            "경량 사본 우선"
        case .originalPriority:
            "항상 원본"
        }
    }

    /// 정책을 정하지 않았을 때 메뉴에 보여 줄 이름입니다(상위 폴더 설정, 없으면 경량 우선).
    public static let defaultMenuTitle = "기본값 (상위 설정 · 경량 우선)"
}

/// 폴더별로 등록한 화질 정책 한 줄입니다(설정 화면 목록용).
public struct FolderQualityPolicyEntry: Equatable, Identifiable, Sendable {
    /// NFC로 정규화한 보관함 기준 폴더 경로입니다.
    public var path: String
    public var policy: FolderQualityPolicy

    public var id: String {
        path
    }

    /// 목록에 크게 보여 줄 폴더 이름입니다(마지막 경로 조각).
    public var displayName: String {
        VaultPath.lastComponent(of: path)
    }

    public init(path: String, policy: FolderQualityPolicy) {
        self.path = VaultPath.normalized(path)
        self.policy = policy
    }
}

/// 상위 폴더로 올라가며 찾은 가장 가까운 화질 정책과 그 폴더 경로입니다.
public struct FolderQualityPolicyMatch: Equatable, Sendable {
    public var path: String
    public var policy: FolderQualityPolicy

    public init(path: String, policy: FolderQualityPolicy) {
        self.path = path
        self.policy = policy
    }
}

/// 파일별로 마지막에 고른 화질과 폴더별 기본 화질 정책을 함께 보관합니다.
///
/// 기기 로컬(`UserDefaults` 등)에 JSON으로 저장하는 순수 값 타입입니다. Drive에는
/// 아무것도 올리지 않습니다. 화질을 고를 때의 우선순위는 다음과 같습니다.
///
/// 1. 파일별로 기억한 화질(`itemID`)이 지금 고를 수 있으면 그 화질
/// 2. 가장 가까운 폴더 정책(현재 폴더 → 상위 폴더 순으로 상속)
/// 3. 앱 기본값(경량 사본 우선: 720p → 480p → 원본)
///
/// 기억한 화질의 사본이 없거나 낡아 지금 고를 수 없으면 2·3번으로 안전하게 내려갑니다.
public struct PlaybackQualityPolicyStore: Codable, Equatable, Sendable {
    /// 파일별 기억 화질입니다(키: 보관함 항목 ID).
    public private(set) var itemQualities: [String: PlaybackQuality]
    /// 폴더별 정책입니다(키: NFC로 정규화한 폴더 경로).
    public private(set) var folderPolicies: [String: FolderQualityPolicy]

    public init(
        itemQualities: [String: PlaybackQuality] = [:],
        folderPolicies: [String: FolderQualityPolicy] = [:]
    ) {
        self.itemQualities = itemQualities.filter { !$0.key.isEmpty }
        var normalized: [String: FolderQualityPolicy] = [:]
        for (path, policy) in folderPolicies {
            normalized[VaultPath.normalized(path)] = policy
        }
        self.folderPolicies = normalized
    }

    // MARK: - 파일별 기억 화질

    /// 이 파일에 기억해 둔 화질입니다. 없으면 `nil`입니다.
    public func itemQuality(forItemID itemID: String) -> PlaybackQuality? {
        itemQualities[itemID]
    }

    /// 사용자가 고른 화질을 이 파일의 기억으로 남깁니다.
    public mutating func saveItemQuality(_ quality: PlaybackQuality, forItemID itemID: String) {
        guard !itemID.isEmpty else {
            return
        }
        itemQualities[itemID] = quality
    }

    /// 이 파일의 기억 화질을 지웁니다.
    public mutating func clearItemQuality(forItemID itemID: String) {
        itemQualities[itemID] = nil
    }

    /// 파일별 기억 화질을 모두 지웁니다.
    public mutating func clearAllItemQualities() {
        itemQualities.removeAll()
    }

    /// 파일별로 기억한 화질의 개수입니다.
    public var rememberedQualityCount: Int {
        itemQualities.count
    }

    // MARK: - 폴더별 화질 정책

    /// 이 폴더 자체에 등록한 정책입니다. 없으면 `nil`(상위 폴더·기본값을 따름)입니다.
    public func folderPolicy(forFolderAt path: String) -> FolderQualityPolicy? {
        folderPolicies[VaultPath.normalized(path)]
    }

    /// 폴더 정책을 등록합니다. `nil`이면 등록을 지워 상위 폴더·기본값을 따르게 합니다.
    public mutating func setFolderPolicy(_ policy: FolderQualityPolicy?, forFolderAt path: String) {
        let normalized = VaultPath.normalized(path)
        if let policy {
            folderPolicies[normalized] = policy
        } else {
            folderPolicies[normalized] = nil
        }
    }

    /// 폴더별 정책을 모두 지웁니다.
    public mutating func clearAllFolderPolicies() {
        folderPolicies.removeAll()
    }

    /// 지정한 폴더에서 시작해 상위 폴더로 올라가며 가장 먼저 찾은 정책입니다.
    public func nearestFolderPolicy(forFolderAt path: String) -> FolderQualityPolicyMatch? {
        var current = VaultPath.normalized(path)
        while true {
            if let policy = folderPolicies[current] {
                return FolderQualityPolicyMatch(path: current, policy: policy)
            }
            guard current != VaultPath.root else {
                return nil
            }
            current = VaultPath.parent(of: current)
        }
    }

    /// 파일이 든 폴더에서 시작해 상위 폴더로 올라가며 가장 먼저 찾은 정책입니다.
    public func nearestFolderPolicy(forFileAt path: String) -> FolderQualityPolicyMatch? {
        nearestFolderPolicy(forFolderAt: VaultPath.parent(of: path))
    }

    /// 등록한 폴더별 정책 목록입니다(경로 순).
    public var folderPolicyEntries: [FolderQualityPolicyEntry] {
        folderPolicies.keys.sorted().compactMap { path in
            folderPolicies[path].map { FolderQualityPolicyEntry(path: path, policy: $0) }
        }
    }

    // MARK: - 처음 고를 화질

    /// 처음 고른 화질이 어디서 정해졌는지입니다.
    public enum QualitySource: Equatable, Sendable {
        /// 파일별로 마지막에 고른 화질을 기억한 값입니다.
        case itemMemory
        /// 가장 가까운 폴더(`path`)에 등록한 정책입니다.
        case folderPolicy(path: String)
        /// 앱 기본값(경량 사본 우선)입니다.
        case appDefault
    }

    /// 처음 고를 화질과 그 근거입니다.
    public struct Resolution: Equatable, Sendable {
        public var quality: PlaybackQuality
        public var source: QualitySource

        public init(quality: PlaybackQuality, source: QualitySource) {
            self.quality = quality
            self.source = source
        }
    }

    /// 경량 사본 우선 기본값(720p → 480p → 원본)입니다.
    public static func liteFirstQuality(available: [PlaybackQuality]) -> PlaybackQuality {
        for quality in LiteCopyName.playbackQualityOrder where available.contains(quality) {
            return quality
        }
        return .original
    }

    /// 파일을 열 때 처음 고를 화질을 정합니다.
    ///
    /// - Parameters:
    ///   - itemID: 보관함 항목 ID입니다(파일별 기억의 키).
    ///   - filePath: 보관함 기준 파일 경로입니다. 파일이 든 폴더와 그 상위 폴더에서 정책을 찾습니다.
    ///   - available: 지금 고를 수 있는 화질입니다(유효한 경량 사본과 원본).
    /// - Returns: 고른 화질과 그 근거입니다. 기억한 화질을 지금 고를 수 없으면
    ///   폴더 정책 → 앱 기본값 순으로 안전하게 내려갑니다.
    public func resolveInitialQuality(
        itemID: String,
        filePath: String,
        available: [PlaybackQuality]
    ) -> Resolution {
        let availableSet = Set(available)
        if let remembered = itemQualities[itemID], availableSet.contains(remembered) {
            return Resolution(quality: remembered, source: .itemMemory)
        }
        if let match = nearestFolderPolicy(forFileAt: filePath) {
            switch match.policy {
            case .originalPriority:
                return Resolution(quality: .original, source: .folderPolicy(path: match.path))
            case .litePriority:
                return Resolution(
                    quality: Self.liteFirstQuality(available: available),
                    source: .folderPolicy(path: match.path)
                )
            }
        }
        return Resolution(quality: Self.liteFirstQuality(available: available), source: .appDefault)
    }

    // MARK: - 저장

    private enum CodingKeys: String, CodingKey {
        case itemQualities
        case folderPolicies
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let items = try container.decodeIfPresent([String: PlaybackQuality].self, forKey: .itemQualities) ?? [:]
        let folders = try container.decodeIfPresent([String: FolderQualityPolicy].self, forKey: .folderPolicies) ?? [:]
        self.init(itemQualities: items, folderPolicies: folders)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(itemQualities, forKey: .itemQualities)
        try container.encode(folderPolicies, forKey: .folderPolicies)
    }

    /// JSON 데이터로 바꿉니다. 키 순서를 고정해 같은 내용이면 같은 바이트가 됩니다.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// 저장해 둔 JSON 데이터에서 되살립니다.
    public static func decoded(from data: Data) throws -> PlaybackQualityPolicyStore {
        try JSONDecoder().decode(PlaybackQualityPolicyStore.self, from: data)
    }
}
