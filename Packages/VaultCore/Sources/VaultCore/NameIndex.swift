import Foundation
import VaultCrypto

/// 로컬 이름 색인입니다. (PRD 5.3, 6.5)
///
/// - 저장소: 시스템 SQLite3(C API 직접 래퍼). GRDB를 쓰지 않는 이유는
///   개발 노트 M4 참조. 파일은 App Group 컨테이너에 두는 것이 전제이며,
///   Google Drive에는 절대 올라가지 않습니다.
/// - WAL 모드 + 작은 페이지 캐시(2MB) + mmap 비활성화로 File Provider
///   Extension 메모리 예산을 지킵니다.
/// - FTS5 가상 테이블 생성이 실패하면 LIKE 부분 검색으로 자동 폴백합니다.
/// - 이름은 NFC 정규화 후 바이그램 토큰으로 색인해 한글 2글자 부분
///   검색이 동작합니다(`SearchTextTokenizer`).
public actor VaultNameIndex {
    public internal(set) var status: NameIndexStatus = .none
    public private(set) var backend: NameIndexBackend = .likeFallback
    public internal(set) var indexAsOf: Date?
    public internal(set) var changesToken: String?

    let database: SQLiteDatabase
    private let forceLikeFallback: Bool

    /// - Parameters:
    ///   - databaseURL: 색인 파일 위치. `nil`이면 인메모리(테스트/미리보기).
    ///   - forceLikeFallback: FTS5 폴백 경로 검증용입니다.
    public init(databaseURL: URL?, forceLikeFallback: Bool = false) throws {
        if let databaseURL {
            try FileManager.default.createDirectory(
                at: databaseURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            database = try SQLiteDatabase(path: databaseURL.path)
        } else {
            database = try SQLiteDatabase(path: ":memory:")
        }
        self.forceLikeFallback = forceLikeFallback
        Self.configure(database)
        backend = try Self.createSchema(database, forceLikeFallback: forceLikeFallback)
        let persisted = Self.loadPersistedState(database)
        status = persisted.status
        indexAsOf = persisted.indexAsOf
        changesToken = persisted.changesToken
    }

    /// SQLite 라이브러리 버전과 FTS5 컴파일 옵션입니다. 진단/보고용입니다.
    public static var sqliteDiagnostics: (version: String, compileOptionFTS5: Bool) {
        (SQLiteDatabase.libraryVersion, SQLiteDatabase.compileOptionIncludesFTS5)
    }

    // MARK: - 구축/갱신

    /// 전체 색인을 다시 만듭니다. 수동 재구축과 최초 구축이 같은 경로를 씁니다.
    public func rebuild(items: [VaultBrowserItem], asOf: Date = Date()) throws {
        status = .building
        do {
            try database.execute("BEGIN IMMEDIATE")
            do {
                try database.execute("DELETE FROM items")
                if backend == .fts5 {
                    try database.execute("DELETE FROM name_fts")
                }
                for item in items where !LiteCopyName.isCompanionName(item.name) {
                    try insert(item)
                }
                try setMeta(key: "status", value: NameIndexStatus.ready.rawValue)
                try setMeta(key: "index_as_of", value: String(asOf.timeIntervalSince1970))
                try database.execute("COMMIT")
            } catch {
                database.executeIgnoringFailure("ROLLBACK")
                throw error
            }
            indexAsOf = asOf
            status = .ready
        } catch {
            status = .failed
            database.executeIgnoringFailure(
                "INSERT OR REPLACE INTO meta(key, value) VALUES('status', 'failed')"
            )
            throw error
        }
    }

    /// Drive Changes 기반 증분 갱신입니다. 새 변경 토큰을 함께 저장합니다.
    public func applyChanges(
        _ changes: [NameIndexChange],
        newChangesToken: String? = nil,
        asOf: Date = Date()
    ) throws {
        try database.execute("BEGIN IMMEDIATE")
        do {
            for change in changes {
                switch change {
                case let .upsert(item):
                    try delete(itemID: item.id)
                    guard !LiteCopyName.isCompanionName(item.name) else {
                        continue
                    }
                    try insert(item)
                case let .removed(itemID):
                    try delete(itemID: itemID)
                }
            }
            if let newChangesToken {
                try setMeta(key: "changes_token", value: newChangesToken)
                changesToken = newChangesToken
            }
            try setMeta(key: "index_as_of", value: String(asOf.timeIntervalSince1970))
            try database.execute("COMMIT")
        } catch {
            database.executeIgnoringFailure("ROLLBACK")
            throw error
        }
        indexAsOf = asOf
        if status != .ready {
            status = .ready
            try? setMeta(key: "status", value: NameIndexStatus.ready.rawValue)
        }
    }

    public func setChangesToken(_ token: String?) throws {
        changesToken = token
        if let token {
            try setMeta(key: "changes_token", value: token)
        } else {
            _ = try database.query("DELETE FROM meta WHERE key = 'changes_token'")
        }
    }

    /// 색인 파일이 깨졌는지 SQLite에 묻습니다. 오래 걸릴 수 있어 오류가 났을 때만 부릅니다.
    public func isDamaged() -> Bool {
        let rows = try? database.query("PRAGMA quick_check(1)")
        return rows?.first?.first?.textValue != "ok"
    }

    // MARK: - 조회

    public func itemCount() throws -> Int {
        let rows = try database.query("SELECT COUNT(*) FROM items")
        return Int(rows.first?.first?.integerValue ?? 0)
    }

    public func item(id: String) throws -> VaultBrowserItem? {
        let rows = try database.query(
            "SELECT \(Self.itemColumns) FROM items WHERE id = ?",
            bindings: [.text(id)]
        )
        // 예전 색인에 남은 경량 사본은 보관함 항목으로 돌려주지 않습니다.
        return rows.first.flatMap(Self.item(from:)).flatMap { item in
            LiteCopyName.isCompanionName(item.name) ? nil : item
        }
    }

    /// 식별자로 찾은 항목들입니다. 색인을 다 만들기 전이면 없는 항목으로 오판하지 않도록 `nil`입니다.
    public func items(ids: [String]) throws -> [VaultBrowserItem]? {
        guard status == .ready else {
            return nil
        }
        return try ids.compactMap { try item(id: $0) }
    }

    /// 폴더 하위 전체 항목입니다. 선택 집계와 범위 검색이 함께 씁니다.
    public func descendants(ofFolderPath path: String) throws -> [VaultBrowserItem] {
        let normalized = VaultPath.normalized(path)
        if normalized == VaultPath.root {
            let rows = try database.query("SELECT \(Self.itemColumns) FROM items")
            return rows.compactMap(Self.item(from:)).filter { !LiteCopyName.isCompanionName($0.name) }
        }
        let rows = try database.query(
            "SELECT \(Self.itemColumns) FROM items WHERE path LIKE ? ESCAPE '\\'",
            bindings: [.text(Self.likeEscaped(normalized) + "/%")]
        )
        return rows.compactMap(Self.item(from:)).filter { !LiteCopyName.isCompanionName($0.name) }
    }

    /// 폴더 하위의 파일 수입니다. 색인을 다 만들기 전이면 `nil`입니다.
    public func fileCount(underFolderPath path: String) throws -> Int? {
        guard status == .ready else {
            return nil
        }
        let normalized = VaultPath.normalized(path)
        let prefix = normalized == VaultPath.root ? "/" : normalized + "/"
        let rows = try database.query(
            "SELECT COUNT(*) FROM items WHERE is_directory = 0 AND path LIKE ? ESCAPE '\\'"
                + " AND name NOT GLOB '*.__cv*.mp4'",
            bindings: [.text(Self.likeEscaped(prefix) + "%")]
        )
        return Int(rows.first?.first?.integerValue ?? 0)
    }

    /// 선택 항목 다중 속성 집계입니다. 폴더는 하위 항목까지 합산합니다.
    /// 색인 기준 시각(`indexAsOf`)을 함께 돌려줍니다.
    public func selectionSummary(selectedIDs: [String]) throws -> BrowserSelectionSummary {
        var selected: [VaultBrowserItem] = []
        var descendants: [VaultBrowserItem] = []
        var seenDescendants = Set<String>()
        for id in selectedIDs {
            guard let item = try item(id: id) else {
                continue
            }
            selected.append(item)
            if item.isDirectory {
                let found = try self.descendants(ofFolderPath: item.path)
                descendants.append(
                    contentsOf: found.filter { seenDescendants.insert($0.id).inserted }
                )
            }
        }
        return BrowserSelectionSummary.summarize(
            selected: selected,
            descendants: descendants,
            indexAsOf: indexAsOf
        )
    }

    // MARK: - 스키마/내부

    static let itemColumns =
        "id, name, is_directory, size, modified_at, parent_id, path, last_download_location"
    static let itemColumnsPrefixed =
        "items.id, items.name, items.is_directory, items.size, items.modified_at, "
            + "items.parent_id, items.path, items.last_download_location"

    private static func configure(_ database: SQLiteDatabase) {
        // WAL은 파일 DB에서만 의미가 있고, 인메모리에서는 무시됩니다.
        database.executeIgnoringFailure("PRAGMA journal_mode=WAL")
        database.executeIgnoringFailure("PRAGMA synchronous=NORMAL")
        database.executeIgnoringFailure("PRAGMA busy_timeout=5000")
        // Extension 메모리 예산: 페이지 캐시 약 2MB, mmap 끔.
        database.executeIgnoringFailure("PRAGMA cache_size=-2000")
        database.executeIgnoringFailure("PRAGMA mmap_size=0")
        database.executeIgnoringFailure("PRAGMA temp_store=MEMORY")
    }

    private static func createSchema(
        _ database: SQLiteDatabase,
        forceLikeFallback: Bool
    ) throws -> NameIndexBackend {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS items (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                name_key TEXT NOT NULL,
                is_directory INTEGER NOT NULL,
                size INTEGER NOT NULL,
                modified_at REAL,
                parent_id TEXT,
                path TEXT NOT NULL,
                parent_path TEXT NOT NULL,
                last_download_location TEXT
            );
            CREATE INDEX IF NOT EXISTS items_parent_path ON items(parent_path);
            CREATE INDEX IF NOT EXISTS items_parent_id ON items(parent_id);
            CREATE TABLE IF NOT EXISTS pending_folders (
                id TEXT PRIMARY KEY,
                path TEXT NOT NULL
            );
            """
        )
        if forceLikeFallback {
            return .likeFallback
        }
        // FTS5 사용 가능 여부는 실제 가상 테이블 생성으로 런타임 확인합니다.
        let created = database.executeIgnoringFailure(
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS name_fts USING fts5(
                search_text,
                tokenize = 'unicode61 remove_diacritics 2'
            )
            """
        )
        return created ? .fts5 : .likeFallback
    }

    private struct PersistedState {
        var status: NameIndexStatus = .none
        var indexAsOf: Date?
        var changesToken: String?
    }

    private static func loadPersistedState(_ database: SQLiteDatabase) -> PersistedState {
        var state = PersistedState()
        let rows = (try? database.query("SELECT key, value FROM meta")) ?? []
        for row in rows {
            guard let key = row.first?.textValue, let value = row.dropFirst().first?.textValue else {
                continue
            }
            switch key {
            case "status":
                state.status = NameIndexStatus(rawValue: value) ?? .none
            case "index_as_of":
                state.indexAsOf = Double(value).map { Date(timeIntervalSince1970: $0) }
            case "changes_token":
                state.changesToken = value
            default:
                break
            }
        }
        return state
    }
}
