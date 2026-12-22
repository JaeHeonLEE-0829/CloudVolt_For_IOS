import Foundation
import VaultCrypto

/// 이름 색인 검색입니다. 본체 타입 길이를 줄이기 위해 분리했습니다.
public extension VaultNameIndex {
    /// 한 번에 보여 주는 검색 결과 수입니다.
    static let maximumSearchResults = 200

    // MARK: - 검색

    /// 이름 부분 검색입니다. 폴더 범위 칩은 `scope`로 표현합니다.
    func search(
        query: String,
        scope: VaultSearchScope = .entireVault,
        limit: Int = VaultNameIndex.maximumSearchResults
    ) throws -> [VaultSearchResult] {
        let terms = SearchTextTokenizer.queryTerms(query)
        guard !terms.isEmpty else {
            return []
        }
        let expression = SearchTextTokenizer.matchExpression(forQuery: query)
        let candidates: [VaultBrowserItem] = if backend == .fts5, let expression {
            try ftsCandidates(expression: expression, scope: scope)
        } else {
            try likeCandidates(terms: terms, scope: scope)
        }
        // 바이그램 거짓 양성을 제거하고 실제 부분 문자열만 남깁니다.
        var results: [VaultSearchResult] = []
        for item in candidates {
            guard !LiteCopyName.isCompanionName(item.name),
                  scope.contains(itemPath: item.path), let offset = SearchTextTokenizer.matchOffset(name: item.name, query: query)
            else {
                continue
            }
            results.append(VaultSearchResult(item: item, matchOffset: offset))
        }
        results.sort(by: Self.resultOrder)
        return Array(results.prefix(max(1, limit)))
    }

    static func resultOrder(_ lhs: VaultSearchResult, _ rhs: VaultSearchResult) -> Bool {
        // 이름 앞부분 일치 우선, 폴더 우선, 이름순입니다.
        if lhs.matchOffset != rhs.matchOffset {
            return lhs.matchOffset < rhs.matchOffset
        }
        if lhs.item.isDirectory != rhs.item.isDirectory {
            return lhs.item.isDirectory
        }
        return lhs.item.nameKey < rhs.item.nameKey
    }

    func ftsCandidates(
        expression: String,
        scope: VaultSearchScope
    ) throws -> [VaultBrowserItem] {
        var sql = """
        SELECT \(Self.itemColumnsPrefixed) FROM name_fts
        JOIN items ON items.rowid = name_fts.rowid
        WHERE name_fts MATCH ? AND items.name NOT GLOB '*.__cv*.mp4'
        """
        var bindings: [SQLiteValue] = [.text(expression)]
        if case let .folder(path) = scope, VaultPath.normalized(path) != VaultPath.root {
            sql += " AND (items.path = ? OR items.path LIKE ? ESCAPE '\\')"
            bindings.append(.text(VaultPath.normalized(path)))
            bindings.append(.text(Self.likeEscaped(VaultPath.normalized(path)) + "/%"))
        }
        // 흔한 글자로 찾아도 수십만 개를 메모리에 올리지 않게 합니다.
        sql += " LIMIT 5000"
        let rows = try database.query(sql, bindings: bindings)
        return rows.compactMap(Self.item(from:))
    }

    func likeCandidates(
        terms: [String],
        scope: VaultSearchScope
    ) throws -> [VaultBrowserItem] {
        var conditions: [String] = []
        var bindings: [SQLiteValue] = []
        for term in terms {
            conditions.append("name_key LIKE ? ESCAPE '\\'")
            bindings.append(.text("%" + Self.likeEscaped(term) + "%"))
        }
        if case let .folder(path) = scope, VaultPath.normalized(path) != VaultPath.root {
            conditions.append("(path = ? OR path LIKE ? ESCAPE '\\')")
            bindings.append(.text(VaultPath.normalized(path)))
            bindings.append(.text(Self.likeEscaped(VaultPath.normalized(path)) + "/%"))
        }
        let sql = "SELECT \(Self.itemColumns) FROM items WHERE "
            + conditions.joined(separator: " AND ")
            + " AND name NOT GLOB '*.__cv*.mp4'"
        let rows = try database.query(sql, bindings: bindings)
        return rows.compactMap(Self.item(from:))
    }
}
