import Foundation
import VaultCore
import XCTest

final class BrowserCoreTests: XCTestCase {
    private func item(
        _ id: String,
        _ name: String,
        directory: Bool = false,
        size: Int64 = 0,
        modifiedAt: Date? = nil,
        path: String? = nil
    ) -> VaultBrowserItem {
        VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: directory,
            size: size,
            modifiedAt: modifiedAt,
            path: path ?? "/" + name
        )
    }

    func testNameValidationRejectsForbiddenReservedAndDuplicates() throws {
        XCTAssertEqual(try VaultNameValidator.validatedName("  보고서.pdf "), "보고서.pdf")
        XCTAssertThrowsError(try VaultNameValidator.validatedName("a/b.txt"))
        XCTAssertThrowsError(try VaultNameValidator.validatedName("CON.txt"))
        XCTAssertThrowsError(try VaultNameValidator.validatedName("이름."))
        XCTAssertThrowsError(try VaultNameValidator.validatedName("보고서.pdf", existingNames: ["보고서.PDF"]))
        // NFD 입력도 NFC 중복으로 잡혀야 합니다.
        let nfd = "\u{1100}\u{1161}.txt"
        XCTAssertThrowsError(try VaultNameValidator.validatedName(nfd, existingNames: ["\u{AC00}.txt"]))
    }

    func testSortingKeepsFoldersFirstInBothDirections() {
        let items = [
            item("1", "b.txt", size: 10),
            item("2", "폴더", directory: true),
            item("3", "a.txt", size: 99),
        ]
        let ascending = BrowserSorter.sorted(items, field: .size, direction: .ascending)
        XCTAssertEqual(ascending.map(\.id), ["2", "1", "3"])
        let descending = BrowserSorter.sorted(items, field: .size, direction: .descending)
        XCTAssertEqual(descending.map(\.id), ["2", "3", "1"])
    }

    func testGroupingByKindAndCollapsedState() {
        var preferences = BrowserDisplayPreferences(groupingField: .kind)
        preferences.collapsedGroupIDs = ["kind-image"]
        let groups = BrowserSorter.grouped(
            [item("1", "사진.jpg"), item("2", "문서.pdf"), item("3", "폴더", directory: true)],
            preferences: preferences
        )
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups.first { $0.id == "kind-image" }?.isCollapsed, true)
        XCTAssertEqual(groups.first { $0.id == "kind-folder" }?.title, "폴더")
    }

    func testGroupingByModifiedDateBuckets() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2_026, month: 12, day: 13, hour: 12)))
        let items = [
            item("1", "오늘.txt", modifiedAt: now),
            item("2", "옛날.txt", modifiedAt: calendar.date(byAdding: .month, value: -3, to: now)),
            item("3", "모름.txt"),
        ]
        let groups = BrowserSorter.grouped(
            items,
            preferences: BrowserDisplayPreferences(groupingField: .modifiedAt),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(Set(groups.map(\.id)), ["date-today", "date-older", "date-unknown"])
    }

    func testFavoritesLimitsDepthAndCycle() throws {
        var engine = FavoritesEngine()
        var parentID: String?
        for depth in 1 ... VaultCoreModule.maximumFavoriteDepth {
            let folder = try engine.createFolder(name: "단계\(depth)", parentID: parentID)
            parentID = folder.id
        }
        XCTAssertThrowsError(try engine.createFolder(name: "너무깊음", parentID: parentID)) { error in
            XCTAssertEqual(error as? FavoritesError, .depthLimitReached)
        }
        XCTAssertThrowsError(try engine.createFolder(name: String(repeating: "가", count: 61)))
        let root = engine.childFolders(of: nil)[0]
        let child = engine.childFolders(of: root.id)[0]
        XCTAssertThrowsError(try engine.moveFolder(id: root.id, toParent: child.id)) { error in
            XCTAssertEqual(error as? FavoritesError, .cycleDetected)
        }
    }

    func testFavoritesFolderAndItemLimits() throws {
        let folders = (0 ..< VaultCoreModule.maximumFavoriteFolders).map {
            FavoriteFolder(id: "f\($0)", name: "폴더\($0)")
        }
        var engine = FavoritesEngine(document: FavoritesDocument(folders: folders))
        XCTAssertThrowsError(try engine.createFolder(name: "초과")) { error in
            XCTAssertEqual(error as? FavoritesError, .folderLimitReached)
        }

        let references = (0 ..< VaultCoreModule.maximumFavoriteItems).map {
            FavoriteItemReference(
                id: "r\($0)",
                itemID: "item\($0)",
                itemPath: "/파일\($0).txt",
                isDirectory: false,
                addedAt: Date(timeIntervalSince1970: 0)
            )
        }
        var itemEngine = FavoritesEngine(document: FavoritesDocument(items: references))
        XCTAssertThrowsError(
            try itemEngine.addItem(itemID: "new", itemPath: "/new.txt", isDirectory: false)
        ) { error in
            XCTAssertEqual(error as? FavoritesError, .itemLimitReached)
        }
    }

    func testFavoritesJSONRoundTripAndDeleteSubtree() async throws {
        var engine = FavoritesEngine()
        let folder = try engine.createFolder(name: "업무")
        let child = try engine.createFolder(name: "2026", parentID: folder.id)
        _ = try engine.addItem(
            itemID: "a",
            itemPath: "/보고서.pdf",
            isDirectory: false,
            folderID: child.id,
            addedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertThrowsError(
            try engine.addItem(itemID: "a", itemPath: "/보고서.pdf", isDirectory: false, folderID: child.id)
        )

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("favorites-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = JSONFavoritesStore(fileURL: url)
        try await store.saveFavorites(engine.document)
        let loaded = try await store.loadFavorites()
        XCTAssertEqual(loaded, engine.document)

        try engine.deleteFolder(id: folder.id)
        XCTAssertTrue(engine.folders.isEmpty)
        XCTAssertTrue(engine.items.isEmpty)
    }

    func testFavoriteDisplayStateDoesNotMisjudgeWithoutIndex() throws {
        var engine = FavoritesEngine()
        let reference = try engine.addItem(itemID: "a", itemPath: "/사진.jpg", isDirectory: false)
        XCTAssertEqual(
            engine.displayState(for: reference, indexedItemsByID: nil),
            .indexUnavailable(path: "/사진.jpg")
        )
        XCTAssertEqual(
            engine.displayState(for: reference, indexedItemsByID: [:]),
            .missing(path: "/사진.jpg")
        )
    }

    func testKeepBothNamingAndMergePlanning() {
        XCTAssertEqual(
            MoveConflictPlanner.uniqueName(for: "보고서.pdf", existingNames: ["보고서.pdf", "보고서 (1).pdf"]),
            "보고서 (2).pdf"
        )
        let moving = [
            item("1", "폴더", directory: true),
            item("2", "파일.txt"),
            item("3", "새파일.txt"),
        ]
        let destination = [
            item("d1", "폴더", directory: true),
            item("d2", "파일.txt"),
        ]
        let mergePlan = MoveConflictPlanner.plan(moving: moving, into: destination, policy: .merge)
        XCTAssertEqual(mergePlan[0].action, .mergeIntoFolder(destinationName: "폴더"))
        XCTAssertEqual(mergePlan[1].action, .rename(destinationName: "파일 (1).txt"))
        XCTAssertEqual(mergePlan[2].action, .move(destinationName: "새파일.txt"))

        let keepBothPlan = MoveConflictPlanner.plan(moving: moving, into: destination, policy: .keepBoth)
        XCTAssertEqual(keepBothPlan[0].action, .rename(destinationName: "폴더 (1)"))
    }

    func testPendingDeletionUndoAndExpiryWithInjectedTime() {
        var manager = PendingDeletionManager()
        let start = Date(timeIntervalSince1970: 1_000)
        let deletion = manager.schedule(
            items: [item("1", "지울파일.txt")],
            duration: .tenSeconds,
            now: start
        )
        XCTAssertEqual(manager.pendingItemIDs, ["1"])
        XCTAssertTrue(manager.collectExpired(now: start.addingTimeInterval(9)).isEmpty)
        XCTAssertEqual(manager.undo(id: deletion.id)?.id, deletion.id)
        XCTAssertTrue(manager.pending.isEmpty)

        _ = manager.schedule(items: [item("2", "만료.txt")], duration: .fiveSeconds, now: start)
        let expired = manager.collectExpired(now: start.addingTimeInterval(5))
        XCTAssertEqual(expired.count, 1)
        XCTAssertTrue(manager.pending.isEmpty)
    }

    func testNavigationHistoryRestoresSelectionAndScrollAnchor() {
        var history = BrowserNavigationHistory()
        history.navigate(to: "/사진")
        history.updateCurrent(scrollAnchorItemID: "photo-9", selectedItemIDs: ["photo-9"])
        history.navigate(to: "/사진/2026")
        XCTAssertEqual(history.currentPath, "/사진/2026")

        let back = history.goBack()
        XCTAssertEqual(back?.path, "/사진")
        XCTAssertEqual(back?.scrollAnchorItemID, "photo-9")
        XCTAssertEqual(back?.selectedItemIDs, ["photo-9"])
        XCTAssertTrue(history.canGoForward)

        history.goHome()
        XCTAssertEqual(history.currentPath, "/")
        XCTAssertFalse(history.canGoForward)
        history.goUp()
        XCTAssertEqual(history.currentPath, "/")
    }

    func testFavoritesEntryStaysAtTheOpenedFolderOnly() {
        var history = BrowserNavigationHistory()
        history.navigate(to: "/문서")
        history.navigate(to: "/사진/여행")
        history.markFavoritesEntry()
        XCTAssertTrue(history.isAtFavoritesEntry)

        // 하위 폴더로 들어가면 즐겨찾기로 돌아가는 칸이 아닙니다.
        history.navigate(to: "/사진/여행/첫날")
        XCTAssertFalse(history.isAtFavoritesEntry)
        history.goBack()
        XCTAssertEqual(history.currentPath, "/사진/여행")
        XCTAssertTrue(history.isAtFavoritesEntry)

        history.clearFavoritesEntry()
        XCTAssertFalse(history.isAtFavoritesEntry)
        // 표시를 지우면 원래 보관함 히스토리로 돌아갑니다.
        history.goBack()
        XCTAssertEqual(history.currentPath, "/문서")
    }

    func testSelectionAndSummary() {
        var selection = BrowserSelection(isSelectionMode: true)
        selection.selectAll(["1", "2", "3"])
        selection.toggle("2")
        XCTAssertEqual(selection.count, 2)
        selection.retainOnly(existingIDs: ["1"])
        XCTAssertEqual(selection.selectedIDs, ["1"])

        let summary = BrowserSelectionSummary.summarize(
            selected: [item("f", "폴더", directory: true), item("a", "사진.jpg", size: 100)],
            descendants: [item("b", "문서.pdf", size: 50)]
        )
        XCTAssertEqual(summary.fileCount, 2)
        XCTAssertEqual(summary.folderCount, 1)
        XCTAssertEqual(summary.totalBytes, 150)
        XCTAssertEqual(summary.kindCounts[.image], 1)
    }

    func testBreadcrumbTrailAndFileKinds() {
        let trail = BreadcrumbSegment.trail(for: "/사진/2026/여행")
        XCTAssertEqual(trail.map(\.title), ["보관함", "사진", "2026", "여행"])
        XCTAssertEqual(trail.last?.path, "/사진/2026/여행")
        XCTAssertEqual(VaultFileKind.classify(name: "영화.MKV", isDirectory: false), .video)
        XCTAssertEqual(VaultFileKind.classify(name: "영화.DivX", isDirectory: false), .video)
        XCTAssertEqual(VaultFileKind.classify(name: "그림.jfif", isDirectory: false), .image)
        XCTAssertEqual(VaultFileKind.classify(name: "백업.7z", isDirectory: false), .archive)
        for (name, kind) in [
            ("a.PSD", VaultFileKind.image), ("a.cr3", .image), ("a.opus", .audio), ("a.aiff", .audio),
            ("a.svg", .document), ("a.rtf", .document), ("a.smi", .text), ("a.egg", .archive), ("a.dll", .app),
            ("a.clip", .unknown),
        ] {
            XCTAssertEqual(VaultFileKind.classify(name: name, isDirectory: false), kind, name)
        }
        let song = { VaultBrowserItem(id: $0, name: $0, isDirectory: false, size: 1, path: "/" + $0) }
        XCTAssertTrue(song("a.flac").playsInMusicPlayer)
        XCTAssertFalse(song("a.wma").playsInMusicPlayer)
        XCTAssertFalse(song("a.mkv").playsInMusicPlayer)
        XCTAssertEqual(BrowserViewMode.iconsExtraLarge.iconCellSize, 192)
    }
}

extension BrowserCoreTests {
    /// 이슈 #27: 보기·정렬·분류 설정이 저장·복원을 왕복하고,
    /// 깨진 데이터에서는 기본값으로 돌아갑니다.
    func testDisplayPreferencesStorageRoundTrip() {
        let preferences = BrowserDisplayPreferences(
            sortField: .modifiedAt,
            sortDirection: .descending,
            groupingField: .kind,
            viewMode: .iconsLarge,
            folderPreviewsEnabled: false,
            collapsedGroupIDs: ["사진"]
        )
        let restored = BrowserDisplayPreferences.decoded(
            fromStorage: preferences.encodedForStorage()
        )
        XCTAssertEqual(restored, preferences)
        XCTAssertEqual(
            BrowserDisplayPreferences.decoded(fromStorage: nil),
            BrowserDisplayPreferences()
        )
        XCTAssertEqual(
            BrowserDisplayPreferences.decoded(fromStorage: Data("깨진값".utf8)),
            BrowserDisplayPreferences()
        )
    }
}

extension BrowserCoreTests {
    /// 여러 폴더에서 모은 같은 이름끼리도 겹치지 않게 합니다.
    func testMovePlanSeparatesSameNamesWithinSelection() {
        let plan = MoveConflictPlanner.plan(
            moving: [item("4", "사진.jpg"), item("5", "사진.jpg")],
            into: [],
            policy: .keepBoth
        )
        XCTAssertEqual(plan.map(\.destinationName), ["사진.jpg", "사진 (1).jpg"])
    }
}
