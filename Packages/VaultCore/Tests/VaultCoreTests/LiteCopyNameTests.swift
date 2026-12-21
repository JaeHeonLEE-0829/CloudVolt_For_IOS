import Foundation
import VaultCore
import XCTest

final class LiteCopyNameTests: XCTestCase {
    private func date(milliseconds: Double) -> Date {
        Date(timeIntervalSince1970: milliseconds / 1_000)
    }

    private func video(
        id: String = "video",
        name: String = "기록 영상.mp4",
        size: Int64 = 1_000,
        modifiedAt: Date? = nil,
        path: String? = nil
    ) -> VaultBrowserItem {
        VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: false,
            size: size,
            modifiedAt: modifiedAt,
            path: path ?? "/영상/\(name)"
        )
    }

    private func companionItem(
        id: String,
        for source: VaultBrowserItem,
        quality: LiteCopyName.Quality,
        modifiedAt: Date? = nil,
        path: String? = nil
    ) -> VaultBrowserItem {
        let name = LiteCopyName.companionName(
            sourceName: source.name,
            quality: quality,
            sourceSize: source.size
        )
        return VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: false,
            size: 120,
            modifiedAt: modifiedAt,
            path: path ?? "/영상/\(name)"
        )
    }

    func testNamesAndParsesKoreanVideoWithItsSize() {
        let name = LiteCopyName.companionName(sourceName: "여행.mp4", quality: .p480, sourceSize: 123_456)
        XCTAssertEqual(name, "여행.mp4.__cv480p.s2n9c.mp4")
        XCTAssertEqual(
            LiteCopyName.parse(name),
            LiteCopyName.Companion(sourceName: "여행.mp4", quality: .p480, sourceSize: 123_456)
        )
        XCTAssertTrue(LiteCopyName.isCompanionName(name))
        XCTAssertFalse(LiteCopyName.isCompanionName("여행.mp4"))
        XCTAssertFalse(LiteCopyName.isCompanionName("notes.__cv480p.txt"))
        XCTAssertNil(LiteCopyName.parse("a.__cv480p.s0.mp4"))
        XCTAssertNil(LiteCopyName.parse("a.__cv480p.s01.mp4"))
        XCTAssertNil(LiteCopyName.parse("a.__cv240p.s1.mp4"))
        XCTAssertNil(LiteCopyName.parse("a.__cv480p.sAB.mp4"))
        XCTAssertNil(
            LiteCopyName.parse(LiteCopyName.companionName(sourceName: name, quality: .p720, sourceSize: 5))
        )
        XCTAssertEqual(
            LiteCopyName.companionPaths(sourcePath: "dir/여행.mp4", sourceSize: 100),
            [
                LiteCopyName.CompanionPath(quality: .p480, path: "dir/여행.mp4.__cv480p.s2s.mp4"),
                LiteCopyName.CompanionPath(quality: .p720, path: "dir/여행.mp4.__cv720p.s2s.mp4"),
            ]
        )
        // 맨 위 폴더의 파일은 경로 구분자 없이 꼬리만 붙습니다.
        XCTAssertEqual(
            LiteCopyName.companionPaths(sourcePath: "clip.mkv", sourceSize: 5).map(\.path),
            ["clip.mkv.__cv480p.s5.mp4", "clip.mkv.__cv720p.s5.mp4"]
        )
    }

    func testRefusesNonVideosCopiesAndNamesOverTheCryptLimit() {
        XCTAssertTrue(LiteCopyName.canMakeLiteCopy(name: "clip.mov", isDirectory: false, size: 10))
        XCTAssertFalse(LiteCopyName.canMakeLiteCopy(name: "photo.jpg", isDirectory: false, size: 10))
        XCTAssertFalse(LiteCopyName.canMakeLiteCopy(name: "clip.mp4", isDirectory: true, size: 10))
        XCTAssertFalse(LiteCopyName.canMakeLiteCopy(name: "clip.mp4", isDirectory: false, size: 0))
        let copy = LiteCopyName.companionName(sourceName: "clip.mp4", quality: .p720, sourceSize: 10)
        XCTAssertFalse(LiteCopyName.canMakeLiteCopy(name: copy, isDirectory: false, size: 10))
        XCTAssertNil(LiteCopyName.makeCopyRefusal(name: "clip.mp4", isDirectory: false, size: 10, quality: .p480))

        let long = String(repeating: "가", count: 45) + ".mp4"
        XCTAssertEqual(LiteCopyName.makeCopyRefusal(name: long, isDirectory: false, size: 10, quality: .p480), LiteCopyName.Refusal.tooLong)
        let fits = String(repeating: "가", count: 35) + ".mp4"
        let fitsName = LiteCopyName.companionName(sourceName: fits, quality: .p480, sourceSize: 1)
        XCTAssertLessThanOrEqual(fitsName.utf8.count, LiteCopyName.maxNameBytes)
        XCTAssertTrue(LiteCopyName.canMakeLiteCopy(name: fits, isDirectory: false, size: 1))
        XCTAssertNil(LiteCopyName.makeCopyRefusal(name: fits, isDirectory: false, size: 1, quality: .p480))
    }

    func testTellsCurrentStaleAndOrphanCopiesApart() {
        let name = LiteCopyName.companionName(sourceName: "a.mp4", quality: .p480, sourceSize: 1_000)
        func copy(_ milliseconds: Double) -> LiteCopyName.FolderEntry {
            LiteCopyName.FolderEntry(name: name, size: 20, modifiedAt: date(milliseconds: milliseconds))
        }
        func source(_ size: Int64, _ milliseconds: Double? = nil) -> LiteCopyName.FolderEntry {
            LiteCopyName.FolderEntry(
                name: "a.mp4",
                size: size,
                modifiedAt: milliseconds.map(date(milliseconds:))
            )
        }
        XCTAssertEqual(LiteCopyName.companionStanding(copy: copy(5_000), source: source(1_000, 1_000)), .current)
        XCTAssertEqual(LiteCopyName.companionStanding(copy: copy(5_000), source: source(999)), .stale)
        XCTAssertEqual(LiteCopyName.companionStanding(copy: copy(5_000), source: nil), .orphan)
        XCTAssertEqual(
            LiteCopyName.companionStanding(copy: copy(5_000), source: source(1_000, 5_000 + 10 * 60_000)),
            .stale
        )
        // 시계 오차 여유: 사본보다 1분 늦은 원본은 아직 같은 파일로 봅니다.
        XCTAssertEqual(
            LiteCopyName.companionStanding(
                copy: copy(5_000),
                source: source(1_000, 5_000 + 60_000),
                now: date(milliseconds: 10_000_000)
            ),
            .current
        )
        // 카메라 시계가 틀려 원본이 먼 미래 날짜여도 바뀐 파일로 보지 않습니다.
        XCTAssertEqual(
            LiteCopyName.companionStanding(
                copy: copy(5_000),
                source: source(1_000, 9_999_999_999_000),
                now: date(milliseconds: 10_000_000)
            ),
            .current
        )
        // 사본보다 나중에 바뀌었고 미래는 아니라면 원본이 교체된 것입니다.
        XCTAssertEqual(
            LiteCopyName.companionStanding(
                copy: copy(5_000),
                source: source(1_000, 5_000 + 10 * 60_000),
                now: date(milliseconds: 10_000_000)
            ),
            .stale
        )
    }

    func testListsStaleCopiesOfAFolderAndHidesAllCopiesFromTheVaultView() {
        let good = LiteCopyName.companionName(sourceName: "good.mp4", quality: .p480, sourceSize: 100)
        let orphan = LiteCopyName.companionName(sourceName: "gone.mp4", quality: .p720, sourceSize: 100)
        let stale = LiteCopyName.companionName(sourceName: "old.mp4", quality: .p480, sourceSize: 100)
        let entries = [
            LiteCopyName.FolderEntry(name: "good.mp4", size: 100),
            LiteCopyName.FolderEntry(name: good, size: 20),
            LiteCopyName.FolderEntry(name: orphan, size: 20),
            LiteCopyName.FolderEntry(name: "old.mp4", size: 250),
            LiteCopyName.FolderEntry(name: stale, size: 20),
            LiteCopyName.FolderEntry(name: "other.mp4", size: 100),
        ]
        XCTAssertEqual(LiteCopyName.staleCompanionNames(entries: entries).sorted(), [orphan, stale].sorted())
        XCTAssertEqual(
            LiteCopyName.shownInVault(entries.map { item(from: $0) }).map(\.name),
            ["good.mp4", "old.mp4", "other.mp4"]
        )
        XCTAssertEqual(LiteCopyName.companionNamesOfSource(sourceName: "good.mp4", entries: entries), [good])
        XCTAssertEqual(
            LiteCopyName.renameCompanionPairs(oldSourceName: "good.mp4", newSourceName: "새 이름.mp4", entries: entries),
            [
                LiteCopyName.RenamePair(
                    fromName: good,
                    toName: LiteCopyName.companionName(sourceName: "새 이름.mp4", quality: .p480, sourceSize: 100)
                ),
            ]
        )
        // 목록이 아닌 폴더 항목([FolderEntry] 대신 VaultBrowserItem)으로도 같은 결과입니다.
        let items = entries.map { item(from: $0) }
        XCTAssertEqual(LiteCopyName.companionNamesOfSource(sourceName: "good.mp4", in: items), [good])
        XCTAssertEqual(LiteCopyName.staleCompanionNames(in: items).sorted(), [orphan, stale].sorted())
    }

    func testValidCompanionsCheckNameFolderSizeAndAge() {
        let sourceDate = Date(timeIntervalSince1970: 5_000)
        let now = Date(timeIntervalSince1970: 10_000)
        let source = video(modifiedAt: sourceDate)
        let copy720 = companionItem(id: "c720", for: source, quality: .p720, modifiedAt: sourceDate.addingTimeInterval(10))
        let copy480 = companionItem(id: "c480", for: source, quality: .p480, modifiedAt: sourceDate.addingTimeInterval(10))
        let found = LiteCopyName.validCompanions(for: source, in: [source, copy480, copy720], now: now)
        XCTAssertEqual(found[.p720]?.id, "c720")
        XCTAssertEqual(found[.p480]?.id, "c480")
        XCTAssertNil(found[.original])

        // 사본을 만든 뒤 원본이 2분 넘게 나중에 바뀐 화질은 낡아서 고르지 않습니다.
        let changedSource = video(modifiedAt: sourceDate.addingTimeInterval(10 * 60))
        let staleFound = LiteCopyName.validCompanions(
            for: changedSource,
            in: [changedSource, copy480, copy720],
            now: Date(timeIntervalSince1970: 20_000)
        )
        XCTAssertTrue(staleFound.isEmpty)

        // 다른 폴더에 같은 이름이 있어도 그 폴더의 사본이 아닙니다.
        let elsewhere = companionItem(
            id: "elsewhere",
            for: source,
            quality: .p480,
            modifiedAt: sourceDate.addingTimeInterval(10),
            path: "/다른 곳/\(LiteCopyName.companionName(sourceName: source.name, quality: .p480, sourceSize: source.size))"
        )
        XCTAssertNil(LiteCopyName.validCompanions(for: source, in: [source, elsewhere], now: now)[.p480])

        // 화질 이름이 원본 크기와 다르면(교체된 원본) 맞지 않습니다.
        let wrongSize = VaultBrowserItem(
            id: "wrong",
            name: LiteCopyName.companionName(sourceName: source.name, quality: .p480, sourceSize: 999),
            isDirectory: false,
            size: 120,
            modifiedAt: sourceDate.addingTimeInterval(10),
            path: "/영상/\(LiteCopyName.companionName(sourceName: source.name, quality: .p480, sourceSize: 999))"
        )
        XCTAssertTrue(LiteCopyName.validCompanions(for: source, in: [source, wrongSize], now: now).isEmpty)

        // 원본이 동영상이 아니거나 사본 자신이면 사본을 찾지 않습니다.
        let photo = video(name: "사진.jpg")
        XCTAssertTrue(LiteCopyName.validCompanions(for: photo, in: [photo, copy720], now: now).isEmpty)
        XCTAssertTrue(LiteCopyName.validCompanions(for: copy480, in: [source, copy480], now: now).isEmpty)
    }

    func testPlaybackQualityMapsToLiteQuality() {
        XCTAssertNil(PlaybackQuality.original.liteQuality)
        XCTAssertEqual(PlaybackQuality.p720.liteQuality, .p720)
        XCTAssertEqual(PlaybackQuality.p480.liteQuality, .p480)
        XCTAssertEqual(PlaybackQuality(liteQuality: .p720), .p720)
        XCTAssertEqual(LiteCopyName.playbackQualityOrder, [.p720, .p480])
    }

    private func item(from entry: LiteCopyName.FolderEntry) -> VaultBrowserItem {
        VaultBrowserItem(
            id: "id-" + entry.name,
            name: entry.name,
            isDirectory: entry.isDirectory,
            size: entry.size,
            modifiedAt: entry.modifiedAt,
            path: "/" + entry.name
        )
    }
}
