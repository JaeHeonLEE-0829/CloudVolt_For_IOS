import Foundation

/// 낡음·고아 판정과 원본을 따라가는 이름 규칙입니다.
public extension LiteCopyName {
    // MARK: - 낡음·고아 판정

    /// 사본이 원본과 어떤 관계인지 판정합니다.
    ///
    /// - `orphan`: 사본이 가리키는 원본이 폴더에 없습니다.
    /// - `stale`: 원본은 있지만 사본을 만들 때와 다른 파일입니다(크기가 다르거나, 원본 수정 시각이
    ///   사본보다 `staleSlackSeconds` 넘게 늦음). 카메라 시계가 틀려 원본이 미래 날짜인 경우는
    ///   "나중에 바뀐 것"으로 보지 않습니다.
    /// - `current`: 아직 그 원본을 가리킵니다.
    static func companionStanding(
        copy: FolderEntry,
        source: FolderEntry?,
        now: Date = Date()
    ) -> Standing {
        guard let parsed = parse(copy.name), let source else {
            return .orphan
        }
        if source.size != parsed.sourceSize {
            return .stale
        }
        if let sourceModified = source.modifiedAt, let copyModified = copy.modifiedAt {
            let sourceMilliseconds = sourceModified.timeIntervalSince1970 * 1_000
            let copyMilliseconds = copyModified.timeIntervalSince1970 * 1_000
            let nowMilliseconds = now.timeIntervalSince1970 * 1_000
            let slack = staleSlackSeconds * 1_000
            // swiftlint:disable opening_brace
            if sourceMilliseconds.isFinite, copyMilliseconds.isFinite, nowMilliseconds.isFinite,
               sourceMilliseconds <= nowMilliseconds + slack,
               sourceMilliseconds > copyMilliseconds + slack
            {
                // swiftlint:enable opening_brace
                return .stale
            }
        }
        return .current
    }

    /// 보관함 항목인 사본과 원본으로 판정합니다.
    static func companionStanding(
        copy: VaultBrowserItem,
        source: VaultBrowserItem?,
        now: Date = Date()
    ) -> Standing {
        companionStanding(
            copy: FolderEntry(copy),
            source: source.map(FolderEntry.init),
            now: now
        )
    }

    /// 폴더의 전체 목록에서 낡았거나 고아가 된 사본 이름들입니다.
    static func staleCompanionNames(
        entries: [FolderEntry],
        now: Date = Date()
    ) -> [String] {
        var stale: [String] = []
        for entry in entries where !entry.isDirectory {
            guard let parsed = parse(entry.name) else {
                continue
            }
            let source = findSource(of: parsed, in: entries)
            if companionStanding(copy: entry, source: source, now: now) != .current {
                stale.append(entry.name)
            }
        }
        return stale
    }

    /// 보관함 항목 목록에서 낡았거나 고아가 된 사본 이름들입니다.
    static func staleCompanionNames(
        in items: [VaultBrowserItem],
        now: Date = Date()
    ) -> [String] {
        staleCompanionNames(entries: items.map(FolderEntry.init), now: now)
    }

    /// 같은 폴더 목록에서 `sourceName` 원본의 사본 이름들입니다(삭제·이름 변경·이동용).
    static func companionNamesOfSource(
        sourceName: String,
        entries: [FolderEntry]
    ) -> [String] {
        var names: [String] = []
        for entry in entries where !entry.isDirectory {
            guard let parsed = parse(entry.name), parsed.sourceName == sourceName else {
                continue
            }
            names.append(entry.name)
        }
        return names
    }

    /// 보관함 항목 목록에서 `sourceName` 원본의 사본 이름들입니다.
    static func companionNamesOfSource(
        sourceName: String,
        in items: [VaultBrowserItem]
    ) -> [String] {
        companionNamesOfSource(sourceName: sourceName, entries: items.map(FolderEntry.init))
    }

    /// 원본이 `oldSourceName`에서 `newSourceName`으로 바뀔 때 사본이 옮겨 갈 이름의 쌍입니다.
    ///
    /// `entries`는 원본이 떠나는 폴더의 목록입니다. 화질과 만들 때의 원본 크기는 그대로 두고
    /// 원본 이름만 새 이름으로 바꿉니다.
    static func renameCompanionPairs(
        oldSourceName: String,
        newSourceName: String,
        entries: [FolderEntry]
    ) -> [RenamePair] {
        companionNamesOfSource(sourceName: oldSourceName, entries: entries).compactMap { name in
            guard let parsed = parse(name) else {
                return nil
            }
            return RenamePair(
                fromName: name,
                toName: companionName(
                    sourceName: newSourceName,
                    quality: parsed.quality,
                    sourceSize: parsed.sourceSize
                )
            )
        }
    }

    /// 보관함 항목 목록에서 원본이 바뀔 때 사본이 옮겨 갈 이름의 쌍입니다.
    static func renameCompanionPairs(
        oldSourceName: String,
        newSourceName: String,
        in items: [VaultBrowserItem]
    ) -> [RenamePair] {
        renameCompanionPairs(
            oldSourceName: oldSourceName,
            newSourceName: newSourceName,
            entries: items.map(FolderEntry.init)
        )
    }

    // MARK: - 숨김

    /// 색인·탐색기·검색에 보여 주면 안 되는 사본을 거릅니다.
    static func shownInVault(_ items: [VaultBrowserItem]) -> [VaultBrowserItem] {
        items.filter { !isCompanionName($0.name) }
    }

    // MARK: - 내부

    private static func findSource(of copy: Companion, in entries: [FolderEntry]) -> FolderEntry? {
        entries.first { !$0.isDirectory && $0.name == copy.sourceName && $0.size > 0 }
    }
}
