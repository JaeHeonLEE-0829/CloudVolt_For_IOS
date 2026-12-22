import Foundation
import VaultCore
import XCTest

final class NameIndexTests: XCTestCase {
    private func item(
        _ id: String,
        _ name: String,
        directory: Bool = false,
        size: Int64 = 0,
        path: String? = nil
    ) -> VaultBrowserItem {
        VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: directory,
            size: size,
            path: path ?? "/" + name
        )
    }

    private var sampleItems: [VaultBrowserItem] {
        [
            item("photo-folder", "사진", directory: true),
            item("trip", "여행 사진.jpg", size: 100, path: "/사진/여행 사진.jpg"),
            item("doc-folder", "문서", directory: true),
            item("report", "한글문서보고서.pdf", size: 200, path: "/문서/한글문서보고서.pdf"),
            item("plan", "가족여행계획.txt", size: 300),
            item("english", "Report Final.pdf", size: 400, path: "/문서/Report Final.pdf"),
            item("memo", "메모.txt", size: 50),
            item("false-positive", "abxcde.txt", size: 10),
        ]
    }

    func testFileCountCoversOnlyFilesUnderFolder() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        let beforeReady = try await index.fileCount(underFolderPath: "/문서")
        XCTAssertNil(beforeReady)
        try await index.rebuild(items: sampleItems + [
            item("sub", "하위", directory: true, path: "/문서/하위"),
            item("deep", "깊은.txt", path: "/문서/하위/깊은.txt"),
            item("similar", "문서2", directory: true),
            item("other", "다른.txt", path: "/문서2/다른.txt"),
        ])
        let documents = try await index.fileCount(underFolderPath: "/문서")
        XCTAssertEqual(documents, 3)
        let everything = try await index.fileCount(underFolderPath: "/")
        XCTAssertEqual(everything, 8)
    }

    /// 아직 읽지 않았거나 색인에 없는 폴더를 비었다고 하지 않습니다.
    func testFileCountIsUnknownUntilFolderIsRead() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        try await index.beginBuild(rootFolderID: "root", changesToken: "1")
        let root = NameIndexFolder(id: "root", path: "/")
        try await index.record([item("empty", "빈 폴더", directory: true)], contentsOf: [root])
        try await index.record([], contentsOf: [NameIndexFolder(id: "empty", path: "/빈 폴더")])
        try await index.finishBuild()
        let confirmedEmpty = try await index.fileCount(underFolderPath: "/빈 폴더")
        XCTAssertEqual(confirmedEmpty, 0)
        let missing = try await index.fileCount(underFolderPath: "/모르는 폴더")
        XCTAssertNil(missing)

        // 나중에 생긴 폴더는 안을 읽기 전까지 모릅니다. 그 위 폴더도 마찬가지입니다.
        var added = item("new", "새 폴더", directory: true, path: "/빈 폴더/새 폴더")
        added.parentID = "empty"
        try await index.applyRemoteChanges([.updated(added)], rootFolderID: "root", newChangesToken: "2")
        let unread = try await index.fileCount(underFolderPath: "/빈 폴더/새 폴더")
        XCTAssertNil(unread)
        let parent = try await index.fileCount(underFolderPath: "/빈 폴더")
        XCTAssertNil(parent)
        try await index.record([], contentsOf: [NameIndexFolder(id: "new", path: "/빈 폴더/새 폴더")])
        let read = try await index.fileCount(underFolderPath: "/빈 폴더/새 폴더")
        XCTAssertEqual(read, 0)
    }

    func testFTS5KoreanSubstringSearch() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        // 이 환경의 시스템 SQLite는 FTS5를 포함합니다. 포함하지 않는
        // 환경에서는 LIKE 폴백이 같은 결과를 내야 합니다.
        let backend = await index.backend
        print("NameIndex backend: \(backend), diagnostics: \(VaultNameIndex.sqliteDiagnostics)")
        try await index.rebuild(items: sampleItems)
        let status = await index.status
        XCTAssertEqual(status, .ready)
        let count = try await index.itemCount()
        XCTAssertEqual(count, sampleItems.count)

        // 한글 2글자 부분 검색: unicode61/trigram 단독으로는 실패하는 케이스입니다.
        let document = try await index.search(query: "문서")
        XCTAssertEqual(Set(document.map(\.item.id)), ["doc-folder", "report"])
        let travel = try await index.search(query: "여행")
        XCTAssertEqual(Set(travel.map(\.item.id)), ["trip", "plan"])
        let report = try await index.search(query: "보고")
        XCTAssertEqual(report.map(\.item.id), ["report"])
        let threeChars = try await index.search(query: "한글문")
        XCTAssertEqual(threeChars.map(\.item.id), ["report"])
        let single = try await index.search(query: "행")
        XCTAssertEqual(Set(single.map(\.item.id)), ["trip", "plan"])
        let memo = try await index.search(query: "메모")
        XCTAssertEqual(memo.map(\.item.id), ["memo"])

        // 영문 부분 검색과 대소문자 무시
        let english = try await index.search(query: "por")
        XCTAssertEqual(english.map(\.item.id), ["english"])
        let upper = try await index.search(query: "REPORT")
        XCTAssertEqual(upper.map(\.item.id), ["english"])

        // 바이그램 거짓 양성 제거: abxcde는 abc를 포함하지 않습니다.
        let falsePositive = try await index.search(query: "abc")
        XCTAssertTrue(falsePositive.isEmpty)

        // 여러 검색어는 모두 포함해야 합니다.
        let multi = try await index.search(query: "사진 여행")
        XCTAssertEqual(multi.map(\.item.id), ["trip"])
        let empty = try await index.search(query: "  ")
        XCTAssertTrue(empty.isEmpty)
    }

    func testFolderScopeChipAndJumpTarget() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        try await index.rebuild(items: sampleItems)

        let scoped = try await index.search(query: "여행", scope: .folder(path: "/사진"))
        XCTAssertEqual(scoped.map(\.item.id), ["trip"])
        let entire = try await index.search(query: "여행", scope: .entireVault)
        XCTAssertEqual(Set(entire.map(\.item.id)), ["trip", "plan"])

        let jump = try XCTUnwrap(scoped.first).jumpTarget
        XCTAssertEqual(jump.itemID, "trip")
        XCTAssertEqual(jump.folderPath, "/사진")
        XCTAssertEqual(jump.itemName, "여행 사진.jpg")
        XCTAssertEqual(VaultSearchScope.folder(path: "/사진").koreanTitle, "사진")
        XCTAssertEqual(VaultSearchScope.entireVault.koreanTitle, "전체 보관함")
    }

    func testIncrementalChangesAndPersistence() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudvault-index-\(UUID().uuidString)", isDirectory: true)
        let databaseURL = directory.appendingPathComponent("name-index.sqlite")
        defer { try? FileManager.default.removeItem(at: directory) }

        let asOf = Date(timeIntervalSince1970: 1_800_000_000)
        do {
            let index = try VaultNameIndex(databaseURL: databaseURL)
            let initialStatus = await index.status
            XCTAssertEqual(initialStatus, .none)
            try await index.rebuild(items: sampleItems, asOf: asOf)
            try await index.applyChanges(
                [
                    .upsert(item("new", "새문서.txt", size: 10, path: "/문서/새문서.txt")),
                    .removed(itemID: "memo"),
                ],
                newChangesToken: "token-2",
                asOf: asOf.addingTimeInterval(60)
            )
            let found = try await index.search(query: "새문서")
            XCTAssertEqual(found.map(\.item.id), ["new"])
            let removed = try await index.search(query: "메모")
            XCTAssertTrue(removed.isEmpty)
        }

        // 다시 열면 상태/토큰/기준 시각이 복원됩니다.
        let reopened = try VaultNameIndex(databaseURL: databaseURL)
        let status = await reopened.status
        XCTAssertEqual(status, .ready)
        let token = await reopened.changesToken
        XCTAssertEqual(token, "token-2")
        let reopenedAsOf = await reopened.indexAsOf
        XCTAssertEqual(reopenedAsOf, asOf.addingTimeInterval(60))
        let count = try await reopened.itemCount()
        XCTAssertEqual(count, sampleItems.count)
    }

    func testLikeFallbackSearch() async throws {
        let index = try VaultNameIndex(databaseURL: nil, forceLikeFallback: true)
        let backend = await index.backend
        XCTAssertEqual(backend, .likeFallback)
        try await index.rebuild(items: sampleItems)
        let results = try await index.search(query: "문서")
        XCTAssertEqual(Set(results.map(\.item.id)), ["doc-folder", "report"])
        let scoped = try await index.search(query: "여행", scope: .folder(path: "/사진"))
        XCTAssertEqual(scoped.map(\.item.id), ["trip"])
    }

    func testSelectionSummaryFromIndex() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        let asOf = Date(timeIntervalSince1970: 1_800_000_000)
        try await index.rebuild(items: sampleItems, asOf: asOf)
        let summary = try await index.selectionSummary(selectedIDs: ["doc-folder", "memo"])
        XCTAssertEqual(summary.folderCount, 1)
        XCTAssertEqual(summary.fileCount, 3)
        XCTAssertEqual(summary.totalBytes, 200 + 400 + 50)
        XCTAssertEqual(summary.kindCounts[.document], 2)
        XCTAssertEqual(summary.kindCounts[.text], 1)
        XCTAssertEqual(summary.indexAsOf, asOf)
    }

    func testNFCNormalizationInIndex() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        // NFD(자모 분리) 이름도 NFC로 색인되어 NFC 검색어로 찾힙니다.
        let decomposed = "한글문서".decomposedStringWithCanonicalMapping + ".txt"
        try await index.rebuild(items: [item("nfd", decomposed)])
        let results = try await index.search(query: "문서")
        XCTAssertEqual(results.map(\.item.id), ["nfd"])
        XCTAssertEqual(results.first?.item.name, "한글문서.txt")
    }

    func testCompanionNamesAreHiddenFromRebuildChangesSearchAndPreviews() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        let companionName = LiteCopyName.companionName(sourceName: "기록 영상.mp4", quality: .p480, sourceSize: 1_000)
        let visible = item("video", "기록 영상.mp4", size: 1_000, path: "/영상/기록 영상.mp4")
        let companion = item("copy", companionName, size: 120, path: "/영상/\(companionName)")
        try await index.rebuild(items: [visible, companion])
        let rebuiltCount = try await index.itemCount()
        XCTAssertEqual(rebuiltCount, 1)
        try await index.applyChanges([
            .upsert(item("copy2", companionName, size: 120, path: "/영상/\(companionName)")),
        ])
        let found = try await index.search(query: "기록")
        XCTAssertEqual(found.map(\.item.id), ["video"])
        let searchedCopy = try await index.search(query: "480")
        XCTAssertTrue(searchedCopy.isEmpty)
        let children = try await index.children(ofFolderPath: "/영상", limit: 10)
        XCTAssertEqual(children.map(\.id), ["video"])
        let fileCount = try await index.fileCount(underFolderPath: "/영상")
        XCTAssertEqual(fileCount, 1)
        let descendants = try await index.descendants(ofFolderPath: "/영상")
        XCTAssertEqual(descendants.map(\.id), ["video"])
        let copy = try await index.item(id: "copy")
        XCTAssertNil(copy)
    }
}

final class RecentSearchStoreTests: XCTestCase {
    func testRecordDedupeAndLimits() async throws {
        let store = RecentSearchStore(fileURL: nil)
        try await store.record("여행")
        try await store.record("문서")
        try await store.record("여행")
        var queries = await store.queries
        XCTAssertEqual(queries, ["여행", "문서"])

        // 대소문자 중복 제거
        try await store.record("Report")
        try await store.record("report")
        queries = await store.queries
        XCTAssertEqual(queries.first, "report")
        XCTAssertEqual(queries.filter { $0.lowercased() == "report" }.count, 1)

        // 기본 최대 4개
        for index in 0 ..< 6 {
            try await store.record("검색\(index)")
        }
        queries = await store.queries
        XCTAssertEqual(queries.count, 4)
        XCTAssertEqual(queries.first, "검색5")

        // 개수 설정 1~10 제한
        try await store.setMaximumCount(100)
        var document = await store.document
        XCTAssertEqual(document.maximumCount, 10)
        try await store.setMaximumCount(0)
        document = await store.document
        XCTAssertEqual(document.maximumCount, 1)
        queries = await store.queries
        XCTAssertEqual(queries.count, 1)
    }

    func testQueryLengthAndDisableAndDelete() async throws {
        let store = RecentSearchStore(fileURL: nil)
        let longQuery = String(repeating: "가", count: 250)
        try await store.record(longQuery)
        var queries = await store.queries
        XCTAssertEqual(queries.first?.count, 200)

        try await store.record("  ")
        queries = await store.queries
        XCTAssertEqual(queries.count, 1)

        try await store.remove(query: queries[0])
        queries = await store.queries
        XCTAssertTrue(queries.isEmpty)

        try await store.record("메모")
        try await store.setEnabled(false)
        queries = await store.queries
        XCTAssertTrue(queries.isEmpty)
        try await store.record("꺼진 상태")
        let document = await store.document
        XCTAssertTrue(document.queries.isEmpty)
        XCTAssertTrue(document.excludedFromBackup)

        try await store.setEnabled(true)
        try await store.record("다시 켬")
        try await store.removeAll()
        queries = await store.queries
        XCTAssertTrue(queries.isEmpty)
    }

    func testPersistenceAndBackupExclusionFlag() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudvault-recent-\(UUID().uuidString)", isDirectory: true)
        let fileURL = directory.appendingPathComponent("recent-searches.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = RecentSearchStore(fileURL: fileURL)
        try await store.record("여행")
        let reopened = RecentSearchStore(fileURL: fileURL)
        let queries = await reopened.queries
        XCTAssertEqual(queries, ["여행"])
        let document = await reopened.document
        XCTAssertTrue(document.excludedFromBackup)
    }
}
