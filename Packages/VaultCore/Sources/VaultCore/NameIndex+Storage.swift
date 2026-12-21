import Foundation
import VaultCrypto

/// 이름 색인 저장 내부입니다. 본체 타입 길이를 줄이기 위해 분리했습니다.
extension VaultNameIndex {
    func setMeta(key: String, value: String) throws {
        _ = try database.query(
            "INSERT OR REPLACE INTO meta(key, value) VALUES(?, ?)",
            bindings: [.text(key), .text(value)]
        )
    }

    func insert(_ item: VaultBrowserItem) throws {
        // 경량 사본은 보관함 항목이 아니라 원본에 딸린 파일이라 색인에 넣지 않습니다.
        guard !LiteCopyName.isCompanionName(item.name) else {
            return
        }
        let normalizedName = VaultNameNormalizer().normalizedName(item.name)
        let normalizedPath = VaultPath.normalized(item.path)
        try deleteSearchText(itemID: item.id)
        _ = try database.query(
            """
            INSERT OR REPLACE INTO items
            (id, name, name_key, is_directory, size, modified_at, parent_id,
             path, parent_path, last_download_location)
            VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            bindings: [
                .text(item.id),
                .text(normalizedName),
                .text(normalizedName.lowercased()),
                .integer(item.isDirectory ? 1 : 0),
                .integer(item.size),
                item.modifiedAt.map { SQLiteValue.real($0.timeIntervalSince1970) } ?? .null,
                item.parentID.map(SQLiteValue.text) ?? .null,
                .text(normalizedPath),
                .text(VaultPath.parent(of: normalizedPath)),
                item.lastDownloadLocation.map(SQLiteValue.text) ?? .null,
            ]
        )
        if backend == .fts5 {
            _ = try database.query(
                "INSERT INTO name_fts(rowid, search_text) VALUES(last_insert_rowid(), ?)",
                bindings: [.text(SearchTextTokenizer.indexText(forName: normalizedName))]
            )
        }
    }

    func delete(itemID: String) throws {
        try deleteSearchText(itemID: itemID)
        _ = try database.query("DELETE FROM items WHERE id = ?", bindings: [.text(itemID)])
    }

    /// 검색 글은 항목과 같은 `rowid`를 씁니다. 글로 찾아 지우면 색인 전체를 훑습니다.
    private func deleteSearchText(itemID: String) throws {
        guard backend == .fts5 else {
            return
        }
        _ = try database.query(
            "DELETE FROM name_fts WHERE rowid = (SELECT rowid FROM items WHERE id = ?)",
            bindings: [.text(itemID)]
        )
    }

    static func item(from row: [SQLiteValue]) -> VaultBrowserItem? {
        guard row.count >= 8,
              let id = row[0].textValue,
              let name = row[1].textValue,
              let path = row[6].textValue
        else {
            return nil
        }
        return VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: (row[2].integerValue ?? 0) != 0,
            size: row[3].integerValue ?? 0,
            modifiedAt: row[4].realValue.map { Date(timeIntervalSince1970: $0) },
            parentID: row[5].textValue,
            path: path,
            lastDownloadLocation: row[7].textValue
        )
    }

    static func likeEscaped(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
