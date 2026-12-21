import Foundation
@testable import VaultMedia
import XCTest

/// 재생 캐시 비우기가 오래 걸리지 않고 백그라운드에서 정리되는지 확인합니다.
final class PlaybackCacheClearTests: XCTestCase {
    private var directoryURL: URL!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-clear-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    private func makeStore(
        settings: PlaybackCacheSettings = .default
    ) -> PlaybackCacheStore {
        PlaybackCacheStore(
            directoryURL: directoryURL,
            settings: settings,
            locationDescription: "테스트 캐시"
        )
    }

    private func trashSiblingNames() throws -> [String] {
        let parent = directoryURL.deletingLastPathComponent()
        let prefix = ".\(directoryURL.lastPathComponent)-trash-"
        return try FileManager.default.contentsOfDirectory(atPath: parent.path)
            .filter { $0.hasPrefix(prefix) }
    }

    func testClearSwapsDirectoryImmediatelyAndDeletesOldFilesInBackground() async throws {
        let store = makeStore()
        // 블록 수천 개를 흉내 낸 캐시를 만듭니다.
        let blockCount = 300
        for index in 0 ..< blockCount {
            try await store.storeBlock(
                data: Data(repeating: UInt8(index % 251), count: 64),
                itemID: "drive-file-id-1",
                blockIndex: index,
                now: t0
            )
        }
        let entryURL = try await store.store(
            data: Data(repeating: 9, count: 100),
            itemID: "drive-file-id-2",
            fileExtension: "mp4",
            now: t0
        )
        // 캐시 항목이 아닌 메모 파일은 비우고 나서도 남습니다.
        let memoURL = directoryURL.appendingPathComponent("메모.txt")
        try Data("남겨 둘 메모".utf8).write(to: memoURL)

        let before = try await store.status()
        XCTAssertEqual(before.entryCount, blockCount + 1)

        let started = Date()
        let freed = try await store.clear()
        let elapsed = Date().timeIntervalSince(started)
        // 파일을 하나씩 지우지 않고 폴더를 통째로 옮기므로 바로 돌아옵니다.
        XCTAssertLessThan(elapsed, 2)
        XCTAssertEqual(freed, Int64(blockCount * 64 + 100))

        // 비우기가 끝난 직후 새 캐시 폴더는 이미 비어 있습니다.
        let after = try await store.status()
        XCTAssertEqual(after.usedByteCount, 0)
        XCTAssertEqual(after.entryCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: entryURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: memoURL.path))

        // 옛 폴더 삭제는 백그라운드에서 끝나고 옛 폴더를 남기지 않습니다.
        await store.waitForBackgroundCleanup()
        XCTAssertTrue(try trashSiblingNames().isEmpty)

        // 비운 뒤에도 바로 다시 저장하고 읽을 수 있습니다.
        try await store.storeBlock(
            data: Data(repeating: 3, count: 32),
            itemID: "drive-file-id-1",
            blockIndex: 0,
            now: t0
        )
        let block = await store.cachedBlock(
            itemID: "drive-file-id-1", blockIndex: 0, now: t0.addingTimeInterval(10)
        )
        XCTAssertEqual(block, Data(repeating: 3, count: 32))
    }

    func testClearKeepsSettingsAndWorksWhenReopened() async throws {
        let store = makeStore()
        try await store.storeBlock(
            data: Data(repeating: 1, count: 100), itemID: "a", blockIndex: 0, now: t0
        )
        _ = try await store.updateSettings(
            PlaybackCacheSettings(capacity: .gigabytes20, expiry: .week), now: t0
        )

        _ = try await store.clear()
        await store.waitForBackgroundCleanup()

        let reopened = PlaybackCacheStore(directoryURL: directoryURL)
        let settings = await reopened.currentSettings()
        XCTAssertEqual(settings.capacity, .gigabytes20)
        XCTAssertEqual(settings.expiry, .week)
        let status = try await reopened.status()
        XCTAssertEqual(status.usedByteCount, 0)
        XCTAssertEqual(status.entryCount, 0)

        try await reopened.storeBlock(
            data: Data(repeating: 4, count: 48), itemID: "a", blockIndex: 0, now: t0
        )
        let block = await reopened.cachedBlock(
            itemID: "a", blockIndex: 0, now: t0.addingTimeInterval(5)
        )
        XCTAssertEqual(block, Data(repeating: 4, count: 48))
    }

    func testClearOnMissingDirectoryReturnsZero() async throws {
        let store = makeStore()
        let freed = try await store.clear()
        XCTAssertEqual(freed, 0)
        let status = try await store.status()
        XCTAssertEqual(status.usedByteCount, 0)
        XCTAssertEqual(status.entryCount, 0)
    }

    func testClearTwiceKeepsNewCacheIntact() async throws {
        let store = makeStore()
        try await store.storeBlock(
            data: Data(repeating: 1, count: 80), itemID: "a", blockIndex: 0, now: t0
        )
        _ = try await store.clear()
        try await store.storeBlock(
            data: Data(repeating: 2, count: 90), itemID: "b", blockIndex: 0, now: t0
        )
        let freed = try await store.clear()
        XCTAssertEqual(freed, 90)
        await store.waitForBackgroundCleanup()
        XCTAssertTrue(try trashSiblingNames().isEmpty)
        let block = await store.cachedBlock(itemID: "b", blockIndex: 0, now: t0)
        XCTAssertNil(block)
        let status = try await store.status()
        XCTAssertEqual(status.usedByteCount, 0)
    }

    func testStaleTrashFromPreviousRunIsRemovedWhenStoreIsCreated() async throws {
        let parent = directoryURL.deletingLastPathComponent()
        let staleTrash = parent.appendingPathComponent(
            ".\(directoryURL.lastPathComponent)-trash-old", isDirectory: true
        )
        try FileManager.default.createDirectory(at: staleTrash, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10).write(
            to: staleTrash.appendingPathComponent("entry-deadbeef.blk")
        )

        let store = makeStore()
        await store.waitForBackgroundCleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleTrash.path))
        let status = try await store.status()
        XCTAssertEqual(status.entryCount, 0)
    }
}
