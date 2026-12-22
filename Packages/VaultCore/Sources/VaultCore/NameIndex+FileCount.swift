import Foundation

/// 폴더 안의 파일 수 세기입니다.
public extension VaultNameIndex {
    /// 폴더 하위의 파일 수입니다. 그 폴더를 아직 다 읽지 않았으면 `nil`입니다.
    func fileCount(underFolderPath path: String) throws -> Int? {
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
        let count = Int(rows.first?.first?.integerValue ?? 0)
        return try isFullyIndexed(folderPath: normalized, prefix: prefix, fileCount: count) ? count : nil
    }

    /// 이 폴더 아래를 모두 읽었는지 여부입니다. 색인에 없는 폴더도 아직 모르는 것으로 봅니다.
    private func isFullyIndexed(folderPath: String, prefix: String, fileCount: Int) throws -> Bool {
        let pending = try database.query(
            "SELECT 1 FROM pending_folders WHERE path = ? OR path LIKE ? ESCAPE '\\' LIMIT 1",
            bindings: [.text(folderPath), .text(Self.likeEscaped(prefix) + "%")]
        )
        guard pending.isEmpty else {
            return false
        }
        if fileCount > 0 || folderPath == VaultPath.root {
            return true
        }
        return try !database.query(
            "SELECT 1 FROM items WHERE parent_path = ? AND path = ? AND is_directory = 1 LIMIT 1",
            bindings: [.text(VaultPath.parent(of: folderPath)), .text(folderPath)]
        ).isEmpty
    }
}
