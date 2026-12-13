import Foundation
import VaultCrypto

/// 최근 검색어 문서입니다. (PRD 5.3)
///
/// 백업 제외 대상입니다. `excludedFromBackup` 플래그를 문서에 명시하고,
/// 실제 파일 속성(`isExcludedFromBackup` 리소스 값) 적용은 Apple 어댑터가
/// 맡습니다. Google Drive에는 절대 올라가지 않습니다.
public struct RecentSearchDocument: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    /// 보관 개수입니다. 1~10으로 제한되며 기본값은 4입니다.
    public var maximumCount: Int
    /// 최신순 검색어 목록입니다. 각 항목은 NFC, 최대 200자입니다.
    public var queries: [String]
    public var excludedFromBackup: Bool

    public static let defaultMaximumCount = 4
    public static let maximumQueryLength = 200

    public init(
        isEnabled: Bool = true,
        maximumCount: Int = RecentSearchDocument.defaultMaximumCount,
        queries: [String] = [],
        excludedFromBackup: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.maximumCount = Self.clampedMaximumCount(maximumCount)
        self.queries = queries
        self.excludedFromBackup = excludedFromBackup
    }

    public static func clampedMaximumCount(_ value: Int) -> Int {
        min(10, max(1, value))
    }

    /// 기록 가능한 형태로 다듬습니다. 빈 검색어는 `nil`입니다.
    public static func sanitizedQuery(_ raw: String) -> String? {
        let normalized = VaultNameNormalizer().normalizedName(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return nil
        }
        return String(normalized.prefix(maximumQueryLength))
    }

    static func dedupeKey(_ query: String) -> String {
        VaultNameNormalizer().normalizedName(query).lowercased()
    }
}

/// 최근 검색어 저장소입니다. 파일이 있으면 JSON으로 영속화하고,
/// 없으면 인메모리로 동작합니다(테스트/미리보기).
public actor RecentSearchStore {
    public private(set) var document: RecentSearchDocument
    private let fileURL: URL?

    public init(fileURL: URL?) {
        self.fileURL = fileURL
        let decoded = fileURL.flatMap { url in
            (try? Data(contentsOf: url)).flatMap {
                try? JSONDecoder().decode(RecentSearchDocument.self, from: $0)
            }
        }
        if let decoded {
            var loaded = decoded
            loaded.maximumCount = RecentSearchDocument.clampedMaximumCount(loaded.maximumCount)
            loaded.excludedFromBackup = true
            document = loaded
        } else {
            document = RecentSearchDocument()
        }
    }

    public var queries: [String] {
        document.isEnabled ? document.queries : []
    }

    public var isEnabled: Bool {
        document.isEnabled
    }

    /// 검색어를 기록합니다. 꺼져 있으면 아무것도 저장하지 않습니다.
    /// NFC/대소문자 기준 중복은 최신 위치로 이동합니다.
    public func record(_ rawQuery: String) throws {
        guard document.isEnabled,
              let query = RecentSearchDocument.sanitizedQuery(rawQuery)
        else {
            return
        }
        let key = RecentSearchDocument.dedupeKey(query)
        document.queries.removeAll { RecentSearchDocument.dedupeKey($0) == key }
        document.queries.insert(query, at: 0)
        document.queries = Array(document.queries.prefix(document.maximumCount))
        try persist()
    }

    public func remove(query: String) throws {
        let key = RecentSearchDocument.dedupeKey(query)
        document.queries.removeAll { RecentSearchDocument.dedupeKey($0) == key }
        try persist()
    }

    public func removeAll() throws {
        document.queries = []
        try persist()
    }

    /// 켜기/끄기입니다. 끄면 저장된 검색어를 즉시 지웁니다.
    public func setEnabled(_ enabled: Bool) throws {
        document.isEnabled = enabled
        if !enabled {
            document.queries = []
        }
        try persist()
    }

    public func setMaximumCount(_ count: Int) throws {
        document.maximumCount = RecentSearchDocument.clampedMaximumCount(count)
        document.queries = Array(document.queries.prefix(document.maximumCount))
        try persist()
    }

    private func persist() throws {
        guard let fileURL else {
            return
        }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(document).write(to: fileURL, options: [.atomic])
    }
}
