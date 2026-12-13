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
        let normalizedName = VaultNameNormalizer().normalizedName(item.name)
        let normalizedPath = VaultPath.normalized(item.path)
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
                "INSERT INTO name_fts(item_id, search_text) VALUES(?, ?)",
                bindings: [
                    .text(item.id),
                    .text(SearchTextTokenizer.indexText(forName: normalizedName)),
                ]
            )
        }
    }

    func delete(itemID: String) throws {
        _ = try database.query("DELETE FROM items WHERE id = ?", bindings: [.text(itemID)])
        if backend == .fts5 {
            _ = try database.query(
                "DELETE FROM name_fts WHERE item_id = ?",
                bindings: [.text(itemID)]
            )
        }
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
