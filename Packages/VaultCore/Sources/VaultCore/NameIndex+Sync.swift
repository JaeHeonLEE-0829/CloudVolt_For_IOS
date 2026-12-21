import Foundation

/// 아직 안을 읽지 않은 폴더입니다.
public struct NameIndexFolder: Equatable, Sendable {
    public var id: String
    public var path: String

    public init(id: String, path: String) {
        self.id = id
        self.path = path
    }
}

/// Drive에서 바뀐 항목 하나입니다.
public enum NameIndexRemoteChange: Equatable, Sendable {
    /// 지워졌거나 휴지통으로 갔거나 보관함 항목이 아닙니다.
    case removed(itemID: String)
    /// 새로 생겼거나 바뀌었습니다. 경로는 색인이 `parentID`로 다시 계산합니다.
    case updated(VaultBrowserItem)
}

/// 색인을 조금씩 만들고 바뀐 것만 반영합니다.
///
/// 아직 읽지 않은 폴더를 함께 저장하므로 앱이 꺼져도 다음 실행에서 이어 만듭니다.
public extension VaultNameIndex {
    /// 색인을 비우고 처음부터 만들기 시작합니다.
    ///
    /// `changesToken`은 만들기 전에 받은 값이어야 만드는 동안 바뀐 것도 놓치지 않습니다.
    func beginBuild(rootFolderID: String, changesToken: String) throws {
        try transaction {
            try deleteEverything()
            try addPending(NameIndexFolder(id: rootFolderID, path: VaultPath.root))
            try setMeta(key: "root_folder_id", value: rootFolderID)
            try setMeta(key: "changes_token", value: changesToken)
            try setMeta(key: "status", value: NameIndexStatus.building.rawValue)
        }
        self.changesToken = changesToken
        indexAsOf = nil
        status = .building
    }

    /// 저장된 색인을 이 보관함에 이어서 쓸 수 있는지 여부입니다.
    func canContinue(rootFolderID: String) throws -> Bool {
        let rows = try database.query("SELECT value FROM meta WHERE key = 'root_folder_id'")
        return rows.first?.first?.textValue == rootFolderID
            && changesToken != nil
            && (status == .ready || status == .building)
    }

    func pendingFolders(limit: Int) throws -> [NameIndexFolder] {
        try database.query(
            "SELECT id, path FROM pending_folders LIMIT ?",
            bindings: [.integer(Int64(limit))]
        ).compactMap { row in
            guard let id = row.first?.textValue, let path = row.last?.textValue else {
                return nil
            }
            return NameIndexFolder(id: id, path: path)
        }
    }

    /// 폴더들에서 읽은 항목을 넣고, 그 안의 폴더를 읽을 목록에 더합니다.
    func record(_ items: [VaultBrowserItem], contentsOf folders: [NameIndexFolder]) throws {
        try transaction {
            for folder in folders {
                _ = try database.query("DELETE FROM pending_folders WHERE id = ?", bindings: [.text(folder.id)])
            }
            for item in items where !LiteCopyName.isCompanionName(item.name) {
                try insert(item)
                if item.isDirectory {
                    try addPending(NameIndexFolder(id: item.id, path: item.path))
                }
            }
        }
    }

    func finishBuild(asOf: Date = Date()) throws {
        try transaction {
            try setMeta(key: "status", value: NameIndexStatus.ready.rawValue)
            try setMeta(key: "index_as_of", value: String(asOf.timeIntervalSince1970))
        }
        indexAsOf = asOf
        status = .ready
    }

    /// Drive에서 바뀐 것을 반영하고 다음 토큰을 저장합니다.
    ///
    /// 처음 보는 폴더는 읽을 목록에 넣습니다. 밖에서 옮겨 왔거나 휴지통에서 되살린
    /// 폴더는 안의 항목이 따로 통지되지 않기 때문입니다.
    func applyRemoteChanges(
        _ changes: [NameIndexRemoteChange],
        rootFolderID: String,
        newChangesToken: String,
        asOf: Date = Date()
    ) throws {
        try transaction {
            for change in changes {
                switch change {
                case let .removed(itemID):
                    try deleteSubtree(itemID: itemID)
                case let .updated(item):
                    try applyUpdate(item, rootFolderID: rootFolderID)
                }
            }
            try setMeta(key: "changes_token", value: newChangesToken)
            try setMeta(key: "index_as_of", value: String(asOf.timeIntervalSince1970))
        }
        changesToken = newChangesToken
        indexAsOf = asOf
    }

    /// 폴더의 직속 항목을 이름순으로 돌려줍니다. 폴더 미리보기에 씁니다.
    func children(ofFolderPath path: String, limit: Int) throws -> [VaultBrowserItem] {
        try database.query(
            "SELECT \(Self.itemColumns) FROM items WHERE parent_path = ? ORDER BY name_key LIMIT ?",
            bindings: [.text(VaultPath.normalized(path)), .integer(Int64(limit))]
        ).compactMap(Self.item(from:)).filter { !LiteCopyName.isCompanionName($0.name) }
    }

    /// 로그아웃할 때 저장된 이름을 모두 지웁니다.
    func clear() throws {
        try transaction {
            try deleteEverything()
            try database.execute("DELETE FROM meta")
        }
        try database.execute("VACUUM")
        changesToken = nil
        indexAsOf = nil
        status = .none
    }
}

private extension VaultNameIndex {
    static let subtreeIDs = """
    WITH RECURSIVE subtree(id) AS (
        SELECT id FROM items WHERE parent_id = ?
        UNION SELECT items.id FROM items JOIN subtree ON items.parent_id = subtree.id
    ) SELECT id FROM subtree
    """

    func transaction(_ body: () throws -> Void) throws {
        try database.execute("BEGIN IMMEDIATE")
        do {
            try body()
            try database.execute("COMMIT")
        } catch {
            database.executeIgnoringFailure("ROLLBACK")
            throw error
        }
    }

    func deleteEverything() throws {
        try database.execute("DELETE FROM items")
        try database.execute("DELETE FROM pending_folders")
        if backend == .fts5 {
            try database.execute("DELETE FROM name_fts")
        }
    }

    func addPending(_ folder: NameIndexFolder) throws {
        _ = try database.query(
            "INSERT OR REPLACE INTO pending_folders(id, path) VALUES(?, ?)",
            bindings: [.text(folder.id), .text(folder.path)]
        )
    }

    func descendantIDs(of itemID: String) throws -> [String] {
        try database.query(Self.subtreeIDs, bindings: [.text(itemID)]).compactMap { $0.first?.textValue }
    }

    func deleteSubtree(itemID: String) throws {
        for id in try descendantIDs(of: itemID) + [itemID] {
            try delete(itemID: id)
            _ = try database.query("DELETE FROM pending_folders WHERE id = ?", bindings: [.text(id)])
        }
    }

    func applyUpdate(_ change: VaultBrowserItem, rootFolderID: String) throws {
        // 경량 사본은 색인에 넣지 않습니다. 예전에 들어 있던 행은 지웁니다.
        guard !LiteCopyName.isCompanionName(change.name) else {
            try deleteSubtree(itemID: change.id)
            return
        }
        let parentPath: String? = if change.parentID == rootFolderID {
            VaultPath.root
        } else {
            try change.parentID.flatMap { try item(id: $0) }.flatMap { $0.isDirectory ? $0.path : nil }
        }
        // 부모를 모르면 보관함 밖으로 나갔거나, 부모 폴더를 읽을 때 함께 들어옵니다.
        guard let parentPath else {
            try deleteSubtree(itemID: change.id)
            return
        }
        let old = try item(id: change.id)
        var updated = change
        updated.path = VaultPath.appending(change.name, to: parentPath)
        try insert(updated)
        guard updated.isDirectory else {
            return
        }
        guard let old else {
            try addPending(NameIndexFolder(id: updated.id, path: updated.path))
            return
        }
        if old.path != updated.path {
            try moveDescendants(of: updated.id, from: old.path, to: updated.path)
        }
    }

    func moveDescendants(of folderID: String, from oldPath: String, to newPath: String) throws {
        for table in ["items", "pending_folders"] {
            _ = try database.query(
                "UPDATE \(table) SET path = ? || substr(path, length(?) + 1) WHERE id IN (\(Self.subtreeIDs))",
                bindings: [.text(newPath), .text(oldPath), .text(folderID)]
            )
        }
        _ = try database.query(
            "UPDATE pending_folders SET path = ? WHERE id = ?",
            bindings: [.text(newPath), .text(folderID)]
        )
        _ = try database.query(
            """
            UPDATE items SET parent_path = ? || substr(parent_path, length(?) + 1)
            WHERE id IN (\(Self.subtreeIDs))
            """,
            bindings: [.text(newPath), .text(oldPath), .text(folderID)]
        )
    }
}
