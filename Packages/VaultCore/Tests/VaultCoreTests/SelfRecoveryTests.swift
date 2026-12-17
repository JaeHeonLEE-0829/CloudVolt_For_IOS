import DriveClient
import Foundation
import VaultCore
import XCTest

final class SelfRecoveryTests: XCTestCase {
    func testSafeModeAfterThreeFailedStartsInWindow() {
        var starts: [TimeInterval] = []
        for now in [1_000.0, 1_020, 1_040] {
            starts = LaunchGuard.recording(now, after: starts)
            XCTAssertFalse(LaunchGuard.needsSafeMode(starts))
        }
        starts = LaunchGuard.recording(1_060, after: starts)
        XCTAssertTrue(LaunchGuard.needsSafeMode(starts))
        // 시간이 지났거나 시계를 되돌렸으면 세지 않습니다.
        XCTAssertEqual(LaunchGuard.recording(9_000, after: starts), [9_000])
        XCTAssertEqual(LaunchGuard.recording(500, after: starts), [500])
    }

    func testDamagedStateComesBackFromBackup() throws {
        let good = try JSONEncoder().encode(["a"])
        var saved: Data?
        var kept: Data?
        func load(_ current: Data?, backup: Data?) -> HealedState<[String]> {
            loadHealing(
                [String].self,
                current: current,
                backup: backup,
                saveBackup: { saved = $0 },
                keepDamaged: { kept = $0 }
            )
        }
        XCTAssertEqual(load(good, backup: nil).value, ["a"])
        XCTAssertEqual(saved, good)
        XCTAssertNil(kept)

        let healed = load(Data("{".utf8), backup: good)
        XCTAssertEqual(healed.value, ["a"])
        XCTAssertTrue(healed.wasDamaged)
        XCTAssertEqual(kept, Data("{".utf8))

        XCTAssertNil(load(Data("{".utf8), backup: nil).value)
        XCTAssertFalse(load(nil, backup: good).wasDamaged)
    }

    func testDamagedTransferQueueIsSetAside() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString).json")
        let damagedURL = url.appendingPathExtension("damaged")
        defer { try? FileManager.default.removeItem(at: damagedURL) }
        try Data("{broken".utf8).write(to: url)
        let reported = expectation(description: "알림")
        let store = JSONTransferQueueStore(fileURL: url) { reported.fulfill() }
        let loaded = try await store.load()
        XCTAssertNil(loaded)
        await fulfillment(of: [reported], timeout: 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: damagedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testUnreadableTransferQueueStopsRestore() async {
        // 폴더는 파일로 읽을 수 없으므로 읽기 오류가 납니다.
        let store = JSONTransferQueueStore(fileURL: FileManager.default.temporaryDirectory)
        do {
            _ = try await store.load()
            XCTFail("읽지 못한 큐를 빈 큐로 보면 안 됩니다")
        } catch {}
    }

    func testTemporaryFailureAndIndexCheck() async throws {
        XCTAssertTrue(isTemporaryFailure(DriveError.networkUnavailable))
        XCTAssertFalse(isTemporaryFailure(DriveError.unauthorized))
        XCTAssertFalse(isTemporaryFailure(CancellationError()))
        let damaged = try await VaultNameIndex(databaseURL: nil).isDamaged()
        XCTAssertFalse(damaged)
    }
}
