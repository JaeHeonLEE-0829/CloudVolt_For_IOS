import Foundation
@testable import VaultMedia
import XCTest

/// 원본 읽기를 원하는 순간까지 붙잡아 두는 가짜 공급자입니다.
private actor GatedMediaDataProvider: MediaDataProvider {
    private let fileSize: Int64
    private var started = false
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []
    private var released = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    init(fileSize: Int64) {
        self.fileSize = fileSize
    }

    func plainSize(itemID _: String) async throws -> Int64 {
        fileSize
    }

    /// 첫 원본 읽기가 시작될 때까지 기다립니다.
    func waitUntilReadStarted() async {
        if started {
            return
        }
        await withCheckedContinuation { startedWaiters.append($0) }
    }

    /// 붙잡아 둔 원본 읽기를 모두 풀어 줍니다.
    func release() {
        released = true
        for waiter in releaseWaiters {
            waiter.resume()
        }
        releaseWaiters.removeAll()
    }

    func readPlainRange(itemID _: String, range: Range<Int64>) async throws -> Data {
        if !started {
            started = true
            for waiter in startedWaiters {
                waiter.resume()
            }
            startedWaiters.removeAll()
        }
        if !released {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
        return Data(repeating: 7, count: range.count)
    }
}

/// 실제 네트워크처럼 취소하면 멈추는 가짜 공급자입니다. `stopHanging` 뒤의 읽기는 바로 끝납니다.
private actor CancellableMediaDataProvider: MediaDataProvider {
    private var hangs = true
    private(set) var hasStarted = false

    func stopHanging() {
        hangs = false
    }

    func plainSize(itemID _: String) async throws -> Int64 {
        10 * 1_024 * 1_024
    }

    func readPlainRange(itemID _: String, range: Range<Int64>) async throws -> Data {
        hasStarted = true
        if hangs {
            try await Task.sleep(for: .seconds(60))
        }
        return Data(repeating: 7, count: range.count)
    }
}

/// 캐시를 비우는 순간 원본을 읽던 요청이 끝나도 캐시가 다시 채워지지 않는지 확인합니다.
final class BlockCacheClearRaceTests: XCTestCase {
    func testRemoveAllCachedBlocksDoesNotLetInflightFetchRewriteCache() async throws {
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("block-clear-race-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let store = PlaybackCacheStore(
            directoryURL: directoryURL,
            settings: .default,
            locationDescription: "테스트 캐시",
            capacityByteCountOverride: nil
        )
        let base = GatedMediaDataProvider(fileSize: 10 * 1_024 * 1_024)
        let provider = BlockCachingMediaDataProvider(base: base, diskCache: store)

        // 원본을 읽다가 멈춘 요청을 만든 뒤, 그 요청이 끝나기 전에 캐시를 비웁니다.
        let readTask = Task {
            try await provider.readPlainRange(itemID: "item", range: 0 ..< 1_024)
        }
        await base.waitUntilReadStarted()
        await provider.removeAllCachedBlocks()
        await base.release()

        let data = try await readTask.value
        XCTAssertEqual(data.count, 1_024)
        // 비우기 전에 시작한 요청은 이번 응답을 돌려주되 캐시에는 다시 쌓지 않습니다.
        let cachedCount = await provider.cachedBlockCount
        XCTAssertEqual(cachedCount, 0)
        let diskBlock = await store.cachedBlock(itemID: "item", blockIndex: 0)
        XCTAssertNil(diskBlock)
        let cachedBytes = await provider.cachedByteCount
        XCTAssertEqual(cachedBytes, 0)
    }

    /// 재생 중에 캐시를 비워도 읽던 요청은 실패하지 않고 원본에서 다시 받아야 합니다.
    func testClearingCacheDoesNotFailReadWaitingOnPrefetch() async throws {
        let base = CancellableMediaDataProvider()
        let provider = BlockCachingMediaDataProvider(base: base)
        let readTask = Task {
            try await provider.readPlainRange(itemID: "item", range: 0 ..< 1_024)
        }
        while await !base.hasStarted {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(50))
        await base.stopHanging()
        await provider.removeAllCachedBlocks()

        let data = try await readTask.value
        XCTAssertEqual(data.count, 1_024)
    }
}
