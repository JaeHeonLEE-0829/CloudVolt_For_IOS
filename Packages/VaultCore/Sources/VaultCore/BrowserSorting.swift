import Foundation

/// 정렬 기준입니다. (PRD 5.2)
public enum BrowserSortField: String, CaseIterable, Codable, Equatable, Sendable {
    case name
    case modifiedAt
    case kind
    case size

    public var koreanTitle: String {
        switch self {
        case .name: "이름"
        case .modifiedAt: "수정일"
        case .kind: "종류"
        case .size: "크기"
        }
    }
}

public enum BrowserSortDirection: String, CaseIterable, Codable, Equatable, Sendable {
    case ascending
    case descending

    public var koreanTitle: String {
        switch self {
        case .ascending: "오름차순"
        case .descending: "내림차순"
        }
    }
}

/// 분류(Grouping) 기준입니다.
public enum BrowserGroupingField: String, CaseIterable, Codable, Equatable, Sendable {
    case none
    case name
    case modifiedAt
    case kind
    case size

    public var koreanTitle: String {
        switch self {
        case .none: "분류 없음"
        case .name: "이름"
        case .modifiedAt: "수정일"
        case .kind: "종류"
        case .size: "크기"
        }
    }
}

/// 보기 모드입니다. 아이콘 크기는 보통 96 / 크게 128 / 아주 크게 192pt입니다.
public enum BrowserViewMode: String, CaseIterable, Codable, Equatable, Sendable {
    case list
    case iconsMedium
    case iconsLarge
    case iconsExtraLarge

    public var koreanTitle: String {
        switch self {
        case .list: "목록"
        case .iconsMedium: "아이콘 보통"
        case .iconsLarge: "아이콘 크게"
        case .iconsExtraLarge: "아이콘 아주 크게"
        }
    }

    /// 아이콘 셀 한 변의 크기(pt)입니다. 목록 모드는 `nil`입니다.
    public var iconCellSize: Double? {
        switch self {
        case .list: nil
        case .iconsMedium: 96
        case .iconsLarge: 128
        case .iconsExtraLarge: 192
        }
    }
}

/// 탐색기 표시 설정입니다.
public struct BrowserDisplayPreferences: Codable, Equatable, Sendable {
    public var sortField: BrowserSortField
    public var sortDirection: BrowserSortDirection
    public var groupingField: BrowserGroupingField
    public var viewMode: BrowserViewMode
    public var folderPreviewsEnabled: Bool
    /// 접힌 그룹 식별자 집합입니다.
    public var collapsedGroupIDs: Set<String>

    public init(
        sortField: BrowserSortField = .name,
        sortDirection: BrowserSortDirection = .ascending,
        groupingField: BrowserGroupingField = .none,
        viewMode: BrowserViewMode = .list,
        folderPreviewsEnabled: Bool = true,
        collapsedGroupIDs: Set<String> = []
    ) {
        self.sortField = sortField
        self.sortDirection = sortDirection
        self.groupingField = groupingField
        self.viewMode = viewMode
        self.folderPreviewsEnabled = folderPreviewsEnabled
        self.collapsedGroupIDs = collapsedGroupIDs
    }

    public mutating func toggleGroupCollapsed(_ groupID: String) {
        if collapsedGroupIDs.contains(groupID) {
            collapsedGroupIDs.remove(groupID)
        } else {
            collapsedGroupIDs.insert(groupID)
        }
    }

    /// 기기 로컬 저장(UserDefaults) 키입니다. 전역 설정으로 유지하며
    /// 폴더별 설정은 두지 않습니다(이슈 #27, UI 재설계는 #19).
    public static let storageKey = "browser.displayPreferences"

    /// 저장용 JSON 데이터입니다. 실패하면 `nil`입니다.
    public func encodedForStorage() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// 저장된 JSON에서 복원합니다. 없거나 형식이 다르면 기본값입니다.
    public static func decoded(fromStorage data: Data?) -> BrowserDisplayPreferences {
        guard let data,
              let decoded = try? JSONDecoder().decode(
                  BrowserDisplayPreferences.self,
                  from: data
              )
        else {
            return BrowserDisplayPreferences()
        }
        return decoded
    }
}

/// 분류 결과 그룹 하나입니다.
public struct BrowserItemGroup: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var items: [VaultBrowserItem]
    public var isCollapsed: Bool

    public init(id: String, title: String, items: [VaultBrowserItem], isCollapsed: Bool = false) {
        self.id = id
        self.title = title
        self.items = items
        self.isCollapsed = isCollapsed
    }
}

/// 정렬·분류 순수 로직입니다. 폴더는 방향과 무관하게 항상 앞에 옵니다.
public enum BrowserSorter {
    public static func sorted(
        _ items: [VaultBrowserItem],
        field: BrowserSortField,
        direction: BrowserSortDirection
    ) -> [VaultBrowserItem] {
        items.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            let order = compare(lhs, rhs, field: field)
            if order != .orderedSame {
                return direction == .ascending ? order == .orderedAscending : order == .orderedDescending
            }
            return lhs.nameKey < rhs.nameKey
        }
    }

    private static func compare(
        _ lhs: VaultBrowserItem,
        _ rhs: VaultBrowserItem,
        field: BrowserSortField
    ) -> ComparisonResult {
        switch field {
        case .name:
            return lhs.name.localizedStandardCompare(rhs.name)
        case .modifiedAt:
            return compareDates(lhs.modifiedAt, rhs.modifiedAt)
        case .kind:
            let order = lhs.kind.koreanTitle.localizedStandardCompare(rhs.kind.koreanTitle)
            return order == .orderedSame
                ? lhs.name.localizedStandardCompare(rhs.name)
                : order
        case .size:
            if lhs.size == rhs.size {
                return .orderedSame
            }
            return lhs.size < rhs.size ? .orderedAscending : .orderedDescending
        }
    }

    private static func compareDates(_ lhs: Date?, _ rhs: Date?) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil):
            return .orderedSame
        case (nil, _):
            return .orderedAscending
        case (_, nil):
            return .orderedDescending
        case let (lhs?, rhs?):
            if lhs == rhs {
                return .orderedSame
            }
            return lhs < rhs ? .orderedAscending : .orderedDescending
        }
    }

    /// 정렬한 뒤 분류 기준으로 그룹을 만듭니다. 분류가 없으면 그룹 하나를 돌려줍니다.
    public static func grouped(
        _ items: [VaultBrowserItem],
        preferences: BrowserDisplayPreferences,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [BrowserItemGroup] {
        let ordered = sorted(items, field: preferences.sortField, direction: preferences.sortDirection)
        guard preferences.groupingField != .none else {
            return [BrowserItemGroup(id: "all", title: "", items: ordered)]
        }
        var groups: [BrowserItemGroup] = []
        var indexByID: [String: Int] = [:]
        for item in ordered {
            let key = groupKey(for: item, field: preferences.groupingField, now: now, calendar: calendar)
            if let index = indexByID[key.id] {
                groups[index].items.append(item)
            } else {
                indexByID[key.id] = groups.count
                groups.append(BrowserItemGroup(
                    id: key.id,
                    title: key.title,
                    items: [item],
                    isCollapsed: preferences.collapsedGroupIDs.contains(key.id)
                ))
            }
        }
        return groups
    }

    private static func groupKey(
        for item: VaultBrowserItem,
        field: BrowserGroupingField,
        now: Date,
        calendar: Calendar
    ) -> (id: String, title: String) {
        switch field {
        case .none:
            ("all", "")
        case .name:
            nameGroupKey(for: item)
        case .modifiedAt:
            dateGroupKey(for: item, now: now, calendar: calendar)
        case .kind:
            ("kind-\(item.kind.rawValue)", item.kind.koreanTitle)
        case .size:
            sizeGroupKey(for: item)
        }
    }

    private static func nameGroupKey(for item: VaultBrowserItem) -> (id: String, title: String) {
        if item.isDirectory {
            return ("name-folder", "폴더")
        }
        guard let first = item.name.first else {
            return ("name-other", "기타")
        }
        if first.isNumber {
            return ("name-digit", "0–9")
        }
        if first.isLetter, first.isASCII {
            let letter = String(first).uppercased()
            return ("name-\(letter)", letter)
        }
        return ("name-korean", "가–힣")
    }

    private static func dateGroupKey(
        for item: VaultBrowserItem,
        now: Date,
        calendar: Calendar
    ) -> (id: String, title: String) {
        guard let modifiedAt = item.modifiedAt else {
            return ("date-unknown", "수정일 알 수 없음")
        }
        if calendar.isDate(modifiedAt, inSameDayAs: now) {
            return ("date-today", "오늘")
        }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)
        if let yesterday, calendar.isDate(modifiedAt, inSameDayAs: yesterday) {
            return ("date-yesterday", "어제")
        }
        if let weekAgo = calendar.date(byAdding: .day, value: -7, to: now), modifiedAt >= weekAgo {
            return ("date-week", "지난 7일")
        }
        if let monthAgo = calendar.date(byAdding: .month, value: -1, to: now), modifiedAt >= monthAgo {
            return ("date-month", "지난 한 달")
        }
        return ("date-older", "그 이전")
    }

    private static func sizeGroupKey(for item: VaultBrowserItem) -> (id: String, title: String) {
        if item.isDirectory {
            return ("size-folder", "폴더")
        }
        switch item.size {
        case ..<1_000_000:
            return ("size-small", "1MB 미만")
        case ..<100_000_000:
            return ("size-medium", "1MB 이상 100MB 미만")
        case ..<1_000_000_000:
            return ("size-large", "100MB 이상 1GB 미만")
        default:
            return ("size-huge", "1GB 이상")
        }
    }
}
