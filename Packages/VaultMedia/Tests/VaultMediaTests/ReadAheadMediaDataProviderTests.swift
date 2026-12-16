import Foundation
@testable import VaultMedia
import XCTest

/// 요청 `gateCount`개가 함께 도착해야 응답하는 공급자입니다.
/// 하나씩 차례로 받으면 시간 초과 오류가 나므로 동시에 받는지 확인할 수 있습니다.
private actor GatedProvider: MediaDataProvider {
    private let fileSize: Int64
    private var gateCount = 1
    private(set) var readRanges: [Range<Int64>] = []

    init(fileSize: Int64) {
        self.fileSize = fileSize
    }

    func setGate(_ count: Int) {
        gateCount = count
    }

    func plainSize(itemID _: String) async throws -> Int64 {
        fileSize
    }

    func readPlainRange(itemID _: String, range: Range<Int64>) async throws -> Data {
        readRanges.append(range)
        for _ in 0 ..< 500 where readRanges.count < gateCount {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard readRanges.count >= gateCount else {
            throw MediaStreamError.incompleteBlock
        }
        return Data(repeating: UInt8(range.lowerBound / 1_048_576), count: range.count)
    }
}

final class ReadAheadMediaDataProviderTests: XCTestCase {
    private let mib: Int64 = 1_024 * 1_024

    func testReadsNextBlocksTogetherAndOnlyOnce() async throws {
        let base = GatedProvider(fileSize: 6 * mib)
        let provider = ReadAheadMediaDataProvider(cache: BlockCachingMediaDataProvider(base: base))

        // 처음 열 때(첫 블록과 끝 블록)는 필요한 블록만 받습니다.
        _ = try await provider.readPlainRange(itemID: "item", range: 0 ..< 2)
        _ = try await provider.readPlainRange(itemID: "item", range: 5 * mib ..< 5 * mib + 2)
        let openingReads = await base.readRanges
        XCTAssertEqual(openingReads.map(\.lowerBound), [0, 5 * mib])

        // 이어서 읽으면 뒤 블록까지 함께 받습니다(2 + 4개가 모여야 응답합니다).
        await base.setGate(6)

        // 미리 받은 블록을 읽으면 같은 블록을 다시 요청하지 않습니다.
        for index in 0 ..< Int64(6) {
            let block = try await provider.readPlainRange(
                itemID: "item", range: index * mib ..< (index + 1) * mib
            )
            XCTAssertEqual(block, Data(repeating: UInt8(index), count: Int(mib)))
        }
        let reads = await base.readRanges
        XCTAssertEqual(
            reads.map(\.lowerBound).sorted(),
            (0 ..< Int64(6)).map { $0 * mib }
        )
    }

    func testPrewarmReadsHeadAndTailTogetherAndOnlyOnce() async throws {
        let base = GatedProvider(fileSize: 6 * mib)
        let cache = BlockCachingMediaDataProvider(base: base)
        // 앞 두 블록과 끝 블록이 함께 도착해야 응답합니다.
        await base.setGate(3)

        try await cache.prewarm(itemID: "item")
        _ = try await cache.readPlainRange(itemID: "item", range: 0 ..< 2)
        _ = try await cache.readPlainRange(itemID: "item", range: 5 * mib ..< 5 * mib + 2)

        let reads = await base.readRanges
        XCTAssertEqual(reads.map(\.lowerBound).sorted(), [0, mib, 5 * mib])
    }
}
