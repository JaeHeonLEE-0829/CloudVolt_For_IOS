import Foundation
@testable import VaultMedia
import XCTest

final class PlaybackCacheStoreTests: XCTestCase {
    private var directoryURL: URL!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-cache-tests-\(UUID().uuidString)", isDirectory: true)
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

    func testStoreStatusAndClear() async throws {
        let store = makeStore()
        let url = try await store.store(
            data: Data(repeating: 7, count: 1_024),
            itemID: "drive-file-id-1",
            fileExtension: "mp4",
            now: t0
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(url.pathExtension, "mp4")
        // 항목 ID가 파일 이름에 노출되지 않습니다.
        XCTAssertFalse(url.lastPathComponent.contains("drive-file-id-1"))

        let status = try await store.status()
        XCTAssertEqual(status.usedByteCount, 1_024)
        XCTAssertEqual(status.entryCount, 1)
        XCTAssertEqual(status.locationText, "테스트 캐시")
        XCTAssertEqual(status.directoryPath, directoryURL.path)
        XCTAssertEqual(status.capacity, .gigabytes10)
        XCTAssertEqual(status.expiry, .day)
        XCTAssertNotNil(status.freeByteCount)
        XCTAssertNotNil(status.totalVolumeByteCount)
        XCTAssertEqual(status.usedText, "1.0KB / 10.0GB")
        let fraction = try XCTUnwrap(status.usageFraction)
        XCTAssertGreaterThan(fraction, 0)
        XCTAssertLessThan(fraction, 0.01)

        let cached = try await store.cachedFileURL(itemID: "drive-file-id-1", now: t0)
        XCTAssertEqual(cached?.path, url.path)
        let missing = try await store.cachedFileURL(itemID: "없는-항목", now: t0)
        XCTAssertNil(missing)

        let freed = try await store.clear()
        XCTAssertEqual(freed, 1_024)
        let after = try await store.status()
        XCTAssertEqual(after.usedByteCount, 0)
        XCTAssertEqual(after.entryCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testExpiryRemovesStaleEntryOnLookupAndPrune() async throws {
        let settings = PlaybackCacheSettings(capacity: .unlimited, expiry: .hour)
        let store = makeStore(settings: settings)
        _ = try await store.store(
            data: Data(repeating: 1, count: 100), itemID: "a", fileExtension: "mp4", now: t0
        )
        _ = try await store.store(
            data: Data(repeating: 2, count: 200), itemID: "b", fileExtension: "mp4", now: t0
        )

        // 30분 뒤 조회하면 접근 시각이 갱신돼 만료가 늦춰집니다.
        let touchedAt = t0.addingTimeInterval(1_800)
        let hit = try await store.cachedFileURL(itemID: "a", now: touchedAt)
        XCTAssertNotNil(hit)

        // 2시간 뒤 정리하면 둘 다 만료됩니다. a의 마지막 접근은 t0+30분이라
        // 1.5시간이 지나 1시간 만료 기준을 넘겼습니다.
        let result = try await store.prune(now: t0.addingTimeInterval(7_200))
        XCTAssertEqual(result.removedEntryCount, 2)
        XCTAssertEqual(result.freedByteCount, 300)
        XCTAssertEqual(result.remainingByteCount, 0)

        // 만료된 항목 조회는 nil이고 파일도 지워집니다.
        _ = try await store.store(
            data: Data(repeating: 3, count: 50), itemID: "c", fileExtension: "mp4", now: t0
        )
        let expired = try await store.cachedFileURL(
            itemID: "c", now: t0.addingTimeInterval(7_200)
        )
        XCTAssertNil(expired)
        let contains = try await store.contains(itemID: "c")
        XCTAssertFalse(contains)
    }

    func testCapacityEvictsOldestFirst() async throws {
        // 내부 오버라이드로 250바이트 상한을 흉내 냅니다(실제 선택지는 5GB부터).
        let settings = PlaybackCacheSettings(capacity: .gigabytes5, expiry: .week)
        let store = makeStore(settings: settings, capacityByteCountOverride: 250)
        _ = try await store.store(
            data: Data(repeating: 1, count: 100), itemID: "old", fileExtension: "mp4",
            now: t0
        )
        _ = try await store.store(
            data: Data(repeating: 2, count: 100), itemID: "mid", fileExtension: "mp4",
            now: t0.addingTimeInterval(60)
        )
        // 세 번째를 넣으면 300 > 250이라 가장 오래된 old가 축출됩니다.
        _ = try await store.store(
            data: Data(repeating: 3, count: 100), itemID: "new", fileExtension: "mp4",
            now: t0.addingTimeInterval(120)
        )
        let status = try await store.status()
        XCTAssertEqual(status.usedByteCount, 200)
        XCTAssertEqual(status.entryCount, 2)
        XCTAssertEqual(status.capacityByteCount, 250)
        let oldContains = try await store.contains(itemID: "old")
        XCTAssertFalse(oldContains)
        let newContains = try await store.contains(itemID: "new")
        XCTAssertTrue(newContains)
    }

    func testEntryLargerThanCapacityThrowsKoreanError() async throws {
        let store = makeStore(capacityByteCountOverride: 10)
        do {
            _ = try await store.store(
                data: Data(repeating: 1, count: 11), itemID: "big",
                fileExtension: "mp4", now: t0
            )
            XCTFail("상한보다 큰 항목은 오류를 던져야 합니다")
        } catch let error as PlaybackCacheError {
            XCTAssertEqual(error, .entryTooLarge)
            XCTAssertEqual(
                error.errorDescription,
                "파일이 재생 캐시 최대 용량보다 커서 저장할 수 없어요."
            )
        }
        let used = try await store.usedByteCount()
        XCTAssertEqual(used, 0)
    }

    func testSettingsPersistAndClearKeepsSettings() async throws {
        let store = makeStore()
        _ = try await store.store(
            data: Data(repeating: 1, count: 100), itemID: "a", fileExtension: "mp4", now: t0
        )
        let updated = try await store.updateSettings(
            PlaybackCacheSettings(capacity: .gigabytes20, expiry: .week), now: t0
        )
        XCTAssertEqual(updated.capacity, .gigabytes20)
        XCTAssertEqual(updated.expiry, .week)
        XCTAssertEqual(updated.usedByteCount, 100)

        // 비워도 설정 파일은 남고, 새 인스턴스가 설정을 읽어 옵니다.
        _ = try await store.clear()
        let reopened = PlaybackCacheStore(directoryURL: directoryURL)
        let settings = await reopened.currentSettings()
        XCTAssertEqual(settings.capacity, .gigabytes20)
        XCTAssertEqual(settings.expiry, .week)
        let status = try await reopened.status()
        XCTAssertEqual(status.usedByteCount, 0)
        XCTAssertEqual(status.capacityByteCount, 20 * 1_024 * 1_024 * 1_024)
    }

    func testUpdateExpiryPrunesImmediately() async throws {
        let settings = PlaybackCacheSettings(capacity: .unlimited, expiry: .week)
        let store = makeStore(settings: settings)
        _ = try await store.store(
            data: Data(repeating: 1, count: 100), itemID: "a", fileExtension: "mp4", now: t0
        )
        // 만료를 1시간으로 줄이고 2시간 뒤 기준으로 적용하면 바로 정리됩니다.
        let status = try await store.updateExpiry(
            .hour, now: t0.addingTimeInterval(7_200)
        )
        XCTAssertEqual(status.usedByteCount, 0)
        XCTAssertEqual(status.entryCount, 0)
    }

    func testAdoptMovesFileAndStoreCopiesFile() async throws {
        let store = makeStore()
        let sourceDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: sourceDirectory, withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: sourceDirectory) }

        let download = sourceDirectory.appendingPathComponent("download.tmp")
        try Data(repeating: 9, count: 512).write(to: download)
        let adopted = try await store.adopt(
            fileAt: download, itemID: "movie", fileExtension: "mov", now: t0
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.path))
        XCTAssertEqual(adopted.pathExtension, "mov")

        let copySource = sourceDirectory.appendingPathComponent("copy.tmp")
        try Data(repeating: 8, count: 256).write(to: copySource)
        _ = try await store.store(
            fileAt: copySource, itemID: "song", fileExtension: "m4a", now: t0
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: copySource.path))

        let used = try await store.usedByteCount()
        XCTAssertEqual(used, 768)
        let removed = try await store.remove(itemID: "movie")
        XCTAssertTrue(removed)
        let usedAfterRemove = try await store.usedByteCount()
        XCTAssertEqual(usedAfterRemove, 256)
    }

    func testReplacingSameItemWithNewExtensionKeepsOneEntry() async throws {
        let store = makeStore()
        _ = try await store.store(
            data: Data(repeating: 1, count: 100), itemID: "a", fileExtension: "mp4", now: t0
        )
        let replaced = try await store.store(
            data: Data(repeating: 2, count: 150), itemID: "a", fileExtension: "mov",
            now: t0.addingTimeInterval(60)
        )
        XCTAssertEqual(replaced.pathExtension, "mov")
        let status = try await store.status()
        XCTAssertEqual(status.entryCount, 1)
        XCTAssertEqual(status.usedByteCount, 150)
    }

    func testUnrelatedFilesAreIgnoredAndKept() async throws {
        try FileManager.default.createDirectory(
            at: directoryURL, withIntermediateDirectories: true
        )
        let unrelated = directoryURL.appendingPathComponent("메모.txt")
        try Data(repeating: 1, count: 999).write(to: unrelated)
        // 깨진 설정 파일은 기본값으로 물러납니다.
        try Data("깨진-json".utf8).write(
            to: directoryURL.appendingPathComponent("settings.json")
        )

        let store = PlaybackCacheStore(directoryURL: directoryURL)
        let settings = await store.currentSettings()
        XCTAssertEqual(settings, .default)
        let status = try await store.status()
        XCTAssertEqual(status.usedByteCount, 0)
        XCTAssertEqual(status.entryCount, 0)

        _ = try await store.clear()
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testUnlimitedCapacityStatusText() async throws {
        let settings = PlaybackCacheSettings(capacity: .unlimited, expiry: .day)
        let store = makeStore(settings: settings)
        _ = try await store.store(
            data: Data(repeating: 1, count: 2_048), itemID: "a", fileExtension: "mp4", now: t0
        )
        let status = try await store.status()
        XCTAssertNil(status.capacityByteCount)
        XCTAssertNil(status.usageFraction)
        XCTAssertNil(status.remainingCapacityByteCount)
        XCTAssertEqual(status.usedText, "2.0KB / 무제한")
        XCTAssertEqual(PlaybackCacheStatus.formattedByteCount(512), "512B")
        XCTAssertEqual(
            PlaybackCacheStatus.formattedByteCount(5 * 1_024 * 1_024 * 1_024), "5.0GB"
        )
    }

    func testDefaultDirectoryEndsWithPlayback() {
        let (url, description) = PlaybackCacheStore.defaultDirectory()
        XCTAssertEqual(url.lastPathComponent, "playback")
        XCTAssertFalse(description.isEmpty)
    }
}
