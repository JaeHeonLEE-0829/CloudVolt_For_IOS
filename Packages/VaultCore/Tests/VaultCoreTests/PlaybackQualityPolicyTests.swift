import VaultCore
import XCTest

/// 파일별 화질 기억과 폴더별 화질 정책의 우선순위·상속·폴백·저장을 확인합니다.
final class PlaybackQualityPolicyTests: XCTestCase {
    private let allQualities: [PlaybackQuality] = [.original, .p720, .p480]

    // MARK: - 앱 기본값

    func testDefaultPrefersHighestAvailableLiteCopy() {
        var store = PlaybackQualityPolicyStore()
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: allQualities),
            .init(quality: .p720, source: .appDefault)
        )
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: [.original, .p480]),
            .init(quality: .p480, source: .appDefault)
        )
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: [.original]),
            .init(quality: .original, source: .appDefault)
        )
        store = PlaybackQualityPolicyStore()
        XCTAssertEqual(store.rememberedQualityCount, 0)
        XCTAssertTrue(store.folderPolicyEntries.isEmpty)
    }

    // MARK: - 파일별 기억

    func testRememberedQualityWinsOverFolderPolicy() {
        var store = PlaybackQualityPolicyStore()
        store.setFolderPolicy(.litePriority, forFolderAt: "/영상")
        store.saveItemQuality(.original, forItemID: "a")
        store.saveItemQuality(.p480, forItemID: "b")

        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: allQualities),
            .init(quality: .original, source: .itemMemory)
        )
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "b", filePath: "/영상/b.mp4", available: allQualities),
            .init(quality: .p480, source: .itemMemory)
        )
        // 기억이 없는 파일은 폴더 정책을 따릅니다.
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "c", filePath: "/영상/c.mp4", available: allQualities),
            .init(quality: .p720, source: .folderPolicy(path: "/영상"))
        )
    }

    func testRememberedQualityFallsBackWhenCopyIsMissingOrStale() {
        var store = PlaybackQualityPolicyStore()
        store.saveItemQuality(.p720, forItemID: "a")

        // 720p 사본이 낡았거나 지워져 지금 고를 수 없으면 남은 사본으로 내려갑니다.
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: [.original, .p480]),
            .init(quality: .p480, source: .appDefault)
        )
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: [.original]),
            .init(quality: .original, source: .appDefault)
        )

        // 폴더가 "항상 원본"이어도 이 파일에 유효한 기억 화질이 있으면 기억이 먼저입니다.
        store.setFolderPolicy(.originalPriority, forFolderAt: "/영상")
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: allQualities),
            .init(quality: .p720, source: .itemMemory)
        )
        // 기억한 720p 사본이 지금 없으면 폴더 정책을 따라 원본으로 내려갑니다.
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: [.original, .p480]),
            .init(quality: .original, source: .folderPolicy(path: "/영상"))
        )
        // 기억이 없는 파일도 폴더 정책을 따릅니다.
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "b", filePath: "/영상/b.mp4", available: allQualities),
            .init(quality: .original, source: .folderPolicy(path: "/영상"))
        )
        // 기억 자체는 지워지지 않아, 사본이 다시 유효해지면 기억한 화질로 돌아옵니다.
        XCTAssertEqual(store.itemQuality(forItemID: "a"), .p720)
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: allQualities),
            .init(quality: .p720, source: .itemMemory)
        )
    }

    func testRememberedOriginalIsAlwaysAvailableAndCanBeCleared() {
        var store = PlaybackQualityPolicyStore()
        store.saveItemQuality(.original, forItemID: "a")
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: allQualities),
            .init(quality: .original, source: .itemMemory)
        )
        XCTAssertEqual(store.rememberedQualityCount, 1)

        store.clearItemQuality(forItemID: "a")
        XCTAssertNil(store.itemQuality(forItemID: "a"))
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: allQualities),
            .init(quality: .p720, source: .appDefault)
        )

        store.saveItemQuality(.p480, forItemID: "a")
        store.saveItemQuality(.p720, forItemID: "b")
        store.clearAllItemQualities()
        XCTAssertEqual(store.rememberedQualityCount, 0)
    }

    func testSavingItemQualityReplacesPreviousChoice() {
        var store = PlaybackQualityPolicyStore()
        store.saveItemQuality(.p720, forItemID: "a")
        store.saveItemQuality(.p480, forItemID: "a")
        XCTAssertEqual(store.itemQuality(forItemID: "a"), .p480)
        XCTAssertEqual(store.rememberedQualityCount, 1)

        // 빈 항목 ID는 기억하지 않습니다.
        store.saveItemQuality(.original, forItemID: "")
        XCTAssertEqual(store.rememberedQualityCount, 1)
    }

    // MARK: - 폴더별 정책

    func testFolderPolicyInheritsFromNearestAncestor() {
        var store = PlaybackQualityPolicyStore()
        store.setFolderPolicy(.originalPriority, forFolderAt: "/영상")

        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/a.mp4", available: allQualities),
            .init(quality: .original, source: .folderPolicy(path: "/영상"))
        )
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "b", filePath: "/영상/가족/2026/b.mp4", available: allQualities),
            .init(quality: .original, source: .folderPolicy(path: "/영상"))
        )
        // 다른 폴더에는 적용되지 않습니다.
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "c", filePath: "/사진/c.mp4", available: allQualities),
            .init(quality: .p720, source: .appDefault)
        )
    }

    func testNearestFolderPolicyOverridesAncestor() {
        var store = PlaybackQualityPolicyStore()
        store.setFolderPolicy(.originalPriority, forFolderAt: "/영상")
        store.setFolderPolicy(.litePriority, forFolderAt: "/영상/가족")

        // 가까운 폴더의 "경량 사본 우선"이 상위의 "항상 원본"을 이깁니다.
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/가족/a.mp4", available: allQualities),
            .init(quality: .p720, source: .folderPolicy(path: "/영상/가족"))
        )
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "b", filePath: "/영상/가족/2026/b.mp4", available: [.original, .p480]),
            .init(quality: .p480, source: .folderPolicy(path: "/영상/가족"))
        )
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "c", filePath: "/영상/기타/c.mp4", available: allQualities),
            .init(quality: .original, source: .folderPolicy(path: "/영상"))
        )

        // 가까운 폴더 정책을 지우면 다시 상위 폴더 정책을 따릅니다.
        store.setFolderPolicy(nil, forFolderAt: "/영상/가족")
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/영상/가족/a.mp4", available: allQualities),
            .init(quality: .original, source: .folderPolicy(path: "/영상"))
        )
    }

    func testRootFolderPolicyAppliesToRootVideosAndAncestorsOfAllFolders() {
        var store = PlaybackQualityPolicyStore()
        store.setFolderPolicy(.originalPriority, forFolderAt: "/")

        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "a", filePath: "/a.mp4", available: allQualities),
            .init(quality: .original, source: .folderPolicy(path: "/"))
        )
        XCTAssertEqual(
            store.resolveInitialQuality(itemID: "b", filePath: "/영상/가족/b.mp4", available: allQualities),
            .init(quality: .original, source: .folderPolicy(path: "/"))
        )
        XCTAssertEqual(store.nearestFolderPolicy(forFolderAt: "/영상/가족")?.path, "/")
        // 상위 폴더에 정책이 없으면 루트 정책을 찾습니다.
        XCTAssertEqual(store.nearestFolderPolicy(forFileAt: "/영상/a.mp4")?.path, "/")
    }

    func testFolderPathIsNormalizedAndPolicyCanBeReplacedOrCleared() {
        var store = PlaybackQualityPolicyStore()
        store.setFolderPolicy(.litePriority, forFolderAt: "/영상/가족/")
        XCTAssertEqual(store.folderPolicy(forFolderAt: "/영상/가족"), .litePriority)
        XCTAssertEqual(store.folderPolicies.count, 1)

        // 같은 경로에 다시 정하면 덮어씁니다.
        store.setFolderPolicy(.originalPriority, forFolderAt: "/영상//가족")
        XCTAssertEqual(store.folderPolicy(forFolderAt: "/영상/가족"), .originalPriority)
        XCTAssertEqual(store.folderPolicies.count, 1)

        // 같은 값으로 다시 정해도 목록이 늘지 않습니다.
        store.setFolderPolicy(.originalPriority, forFolderAt: "/영상/가족")
        XCTAssertEqual(store.folderPolicies.count, 1)

        store.setFolderPolicy(nil, forFolderAt: "/영상/가족")
        XCTAssertNil(store.folderPolicy(forFolderAt: "/영상/가족"))
        XCTAssertTrue(store.folderPolicyEntries.isEmpty)
    }

    func testFolderPolicyEntriesAreSortedAndClearable() {
        var store = PlaybackQualityPolicyStore()
        store.setFolderPolicy(.originalPriority, forFolderAt: "/영상/가족")
        store.setFolderPolicy(.litePriority, forFolderAt: "/문서")
        store.setFolderPolicy(.originalPriority, forFolderAt: "/영상")

        let entries = store.folderPolicyEntries
        XCTAssertEqual(entries.map(\.path), ["/문서", "/영상", "/영상/가족"])
        XCTAssertEqual(entries.map(\.policy), [.litePriority, .originalPriority, .originalPriority])
        XCTAssertEqual(entries.last?.displayName, "가족")
        XCTAssertEqual(entries.last?.id, "/영상/가족")
        XCTAssertEqual(FolderQualityPolicy.allCases.map(\.koreanTitle), ["경량 사본 우선", "항상 원본"])

        store.clearAllFolderPolicies()
        XCTAssertTrue(store.folderPolicies.isEmpty)
        XCTAssertTrue(store.folderPolicyEntries.isEmpty)
    }

    // MARK: - 저장

    func testStoreRoundTripsThroughJSONAndToleratesMissingKeys() throws {
        var store = PlaybackQualityPolicyStore()
        store.saveItemQuality(.p480, forItemID: "video-1")
        store.setFolderPolicy(.originalPriority, forFolderAt: "/영상/가족")

        let data = try store.encoded()
        let restored = try PlaybackQualityPolicyStore.decoded(from: data)
        XCTAssertEqual(restored, store)
        XCTAssertEqual(restored.itemQuality(forItemID: "video-1"), .p480)
        XCTAssertEqual(restored.folderPolicy(forFolderAt: "/영상/가족"), .originalPriority)

        // 키가 빠진 예전 데이터도 빈 저장소로 읽습니다.
        let empty = try PlaybackQualityPolicyStore.decoded(from: Data("{}".utf8))
        XCTAssertEqual(empty, PlaybackQualityPolicyStore())

        // 잘못된 데이터는 거절합니다.
        XCTAssertThrowsError(try PlaybackQualityPolicyStore.decoded(from: Data("not json".utf8)))
    }
}
