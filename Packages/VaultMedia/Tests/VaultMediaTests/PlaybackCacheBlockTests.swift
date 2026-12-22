import Foundation
@testable import VaultMedia
import XCTest

final class PlaybackCacheBlockTests: XCTestCase {
    private var directoryURL: URL!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-block-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    private func makeStore(
        settings: PlaybackCacheSettings = .default,
        capacityByteCountOverride: Int64? = nil
    ) -> PlaybackCacheStore {
        PlaybackCacheStore(
            directoryURL: directoryURL,
            settings: settings,
            locationDescription: "테스트 캐시",
            capacityByteCountOverride: capacityByteCountOverride
        )
    }

    // MARK: - 스트리밍 블록 캐시 (2026-12-21)

    func testBlockStoreLookupStatusAndClear() async throws {
        let store = makeStore()
        try await store.storeBlock(
            data: Data(repeating: 5, count: 300), itemID: "drive-file-id-1",
            blockIndex: 0, now: t0
        )
        try await store.storeBlock(
            data: Data(repeating: 6, count: 200), itemID: "drive-file-id-1",
            blockIndex: 1, now: t0
        )
        let block0 = await store.cachedBlock(
            itemID: "drive-file-id-1", blockIndex: 0, now: t0.addingTimeInterval(10)
        )
        XCTAssertEqual(block0, Data(repeating: 5, count: 300))
        let missing = await store.cachedBlock(
            itemID: "drive-file-id-1", blockIndex: 2, now: t0
        )
        XCTAssertNil(missing)

        let status = try await store.status()
        XCTAssertEqual(status.usedByteCount, 500)
        XCTAssertEqual(status.entryCount, 2)
        // 파일 이름에는 항목 ID·블록 키가 드러나지 않고 .blk 확장자를 씁니다.
        let names = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names.allSatisfy { $0.hasPrefix("entry-") && $0.hasSuffix(".blk") })
        XCTAssertFalse(names.contains { $0.contains("drive-file-id-1") })

        let freed = try await store.clear()
        XCTAssertEqual(freed, 500)
        let afterClear = await store.cachedBlock(
            itemID: "drive-file-id-1", blockIndex: 0, now: t0
        )
        XCTAssertNil(afterClear)
        let usedAfterClear = try await store.usedByteCount()
        XCTAssertEqual(usedAfterClear, 0)
    }

    func testBlockExpiryDeletesStaleBlockOnLookup() async throws {
        let settings = PlaybackCacheSettings(capacity: .unlimited, expiry: .hour)
        let store = makeStore(settings: settings)
        try await store.storeBlock(
            data: Data(repeating: 1, count: 64), itemID: "a", blockIndex: 0, now: t0
        )
        // 30분 뒤 읽으면 접근 시각이 갱신되어 만료가 늦춰집니다.
        let touched = await store.cachedBlock(
            itemID: "a", blockIndex: 0, now: t0.addingTimeInterval(1_800)
        )
        XCTAssertNotNil(touched)
        // 마지막 접근에서 1시간이 지난 뒤 조회하면 만료되어 파일을 지웁니다.
        let expired = await store.cachedBlock(
            itemID: "a", blockIndex: 0, now: t0.addingTimeInterval(5_500)
        )
        XCTAssertNil(expired)
        let used = try await store.usedByteCount()
        XCTAssertEqual(used, 0)
    }

    func testBlockCapacityEvictsOldestBlock() async throws {
        let settings = PlaybackCacheSettings(capacity: .gigabytes5, expiry: .week)
        let store = makeStore(settings: settings, capacityByteCountOverride: 250)
        try await store.storeBlock(
            data: Data(repeating: 1, count: 100), itemID: "a", blockIndex: 0, now: t0
        )
        try await store.storeBlock(
            data: Data(repeating: 2, count: 100), itemID: "a", blockIndex: 1,
            now: t0.addingTimeInterval(60)
        )
        // 세 번째 블록을 넣으면 300 > 250이라 가장 오래된 블록 0이 축출됩니다.
        try await store.storeBlock(
            data: Data(repeating: 3, count: 100), itemID: "a", blockIndex: 2,
            now: t0.addingTimeInterval(120)
        )
        let used = try await store.usedByteCount()
        XCTAssertEqual(used, 200)
        let oldest = await store.cachedBlock(
            itemID: "a", blockIndex: 0, now: t0.addingTimeInterval(120)
        )
        XCTAssertNil(oldest)
        let kept1 = await store.cachedBlock(
            itemID: "a", blockIndex: 1, now: t0.addingTimeInterval(120)
        )
        let kept2 = await store.cachedBlock(
            itemID: "a", blockIndex: 2, now: t0.addingTimeInterval(120)
        )
        XCTAssertEqual(kept1, Data(repeating: 2, count: 100))
        XCTAssertEqual(kept2, Data(repeating: 3, count: 100))
    }

    /// 다시 찾지 않은 블록도 다음 실행의 첫 저장 때 만료 기준으로 지워집니다.
    func testExpiredBlocksArePrunedOnNextLaunch() async throws {
        let settings = PlaybackCacheSettings(capacity: .gigabytes10, expiry: .day)
        try await makeStore(settings: settings).storeBlock(
            data: Data(repeating: 1, count: 100), itemID: "old", blockIndex: 0, now: t0
        )
        let relaunched = makeStore(settings: settings)
        try await relaunched.storeBlock(
            data: Data(repeating: 2, count: 50), itemID: "new", blockIndex: 0,
            now: t0.addingTimeInterval(2 * 86_400)
        )
        let used = try await relaunched.usedByteCount()
        XCTAssertEqual(used, 50)
    }

    /// 상한이 찬 뒤 블록마다 폴더 전체를 훑지 않도록 5%쯤 여유를 두고 지웁니다.
    func testFullCacheEvictsWithHeadroom() async throws {
        let mib = 1_024 * 1_024
        let store = makeStore(capacityByteCountOverride: Int64(20 * mib))
        for index in 0 ..< 21 {
            try await store.storeBlock(
                data: Data(repeating: 1, count: mib), itemID: "a", blockIndex: index,
                now: t0.addingTimeInterval(Double(index))
            )
        }
        let used = try await store.usedByteCount()
        XCTAssertEqual(used, Int64(19 * mib))
        let newest = await store.cachedBlock(
            itemID: "a", blockIndex: 20, now: t0.addingTimeInterval(21)
        )
        XCTAssertNotNil(newest)
    }

    func testBlockTooLargeForCapacityIsNotStored() async throws {
        let store = makeStore(capacityByteCountOverride: 10)
        do {
            try await store.storeBlock(
                data: Data(repeating: 1, count: 11), itemID: "a", blockIndex: 0, now: t0
            )
            XCTFail("상한보다 큰 블록은 오류를 던져야 합니다")
        } catch let error as PlaybackCacheError {
            XCTAssertEqual(error, .entryTooLarge)
        }
        let used = try await store.usedByteCount()
        XCTAssertEqual(used, 0)
    }

    func testBlockReplacementKeepsUsageAccurateAndPruneIncludesBlocks() async throws {
        let settings = PlaybackCacheSettings(capacity: .gigabytes10, expiry: .hour)
        let store = makeStore(settings: settings)
        try await store.storeBlock(
            data: Data(repeating: 1, count: 100), itemID: "a", blockIndex: 0, now: t0
        )
        try await store.storeBlock(
            data: Data(repeating: 2, count: 150), itemID: "a", blockIndex: 0,
            now: t0.addingTimeInterval(5)
        )
        let status = try await store.status()
        XCTAssertEqual(status.usedByteCount, 150)
        XCTAssertEqual(status.entryCount, 1)
        let data = await store.cachedBlock(
            itemID: "a", blockIndex: 0, now: t0.addingTimeInterval(6)
        )
        XCTAssertEqual(data, Data(repeating: 2, count: 150))

        // prune도 같은 항목 파일 경로로 블록을 정리합니다.
        let result = try await store.prune(now: t0.addingTimeInterval(7_200))
        XCTAssertEqual(result.removedEntryCount, 1)
        XCTAssertEqual(result.freedByteCount, 150)
        XCTAssertEqual(result.remainingByteCount, 0)
    }

    func testRemoveBlocksRemovesOnlyTargetItem() async throws {
        let store = makeStore()
        try await store.storeBlock(
            data: Data(repeating: 1, count: 32), itemID: "a", blockIndex: 0, now: t0
        )
        try await store.storeBlock(
            data: Data(repeating: 2, count: 32), itemID: "a", blockIndex: 1, now: t0
        )
        try await store.storeBlock(
            data: Data(repeating: 3, count: 32), itemID: "b", blockIndex: 0, now: t0
        )
        let removed = await store.removeBlocks(itemID: "a", blockCount: 2)
        XCTAssertEqual(removed, 2)
        let removedBlock = await store.cachedBlock(itemID: "a", blockIndex: 1, now: t0)
        XCTAssertNil(removedBlock)
        let kept = await store.cachedBlock(itemID: "b", blockIndex: 0, now: t0)
        XCTAssertEqual(kept, Data(repeating: 3, count: 32))
        let used = try await store.usedByteCount()
        XCTAssertEqual(used, 32)
    }
}
