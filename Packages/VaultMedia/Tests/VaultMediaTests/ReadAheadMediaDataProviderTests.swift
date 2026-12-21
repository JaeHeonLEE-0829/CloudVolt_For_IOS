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

        // 처음 열 때는 첫 블록·끝 블록(HEAD 2 + TAIL 1)만 받습니다.
        _ = try await provider.readPlainRange(itemID: "item", range: 0 ..< 2)
        _ = try await provider.readPlainRange(itemID: "item", range: 5 * mib ..< 5 * mib + 2)
        let openingReads = await base.readRanges
        XCTAssertEqual(openingReads.map(\.lowerBound).sorted(), [0, mib, 5 * mib])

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

    // MARK: - 큰 파일 스트리밍 개선 (2026-12-21)

    func testBlockSizedStreamingReadStartsReadAheadWithoutPreviousBlock() async throws {
        let base = GatedProvider(fileSize: 12 * mib)
        let provider = ReadAheadMediaDataProvider(cache: BlockCachingMediaDataProvider(base: base))
        let aheadBlocks = Int(ReadAheadMediaDataProvider.readAheadByteCount / mib) + 1
        // 앞 블록이 하나도 없는 첫 1MB 스트리밍 읽기가 블록들을 함께 받아야 합니다.
        await base.setGate(Swift.min(aheadBlocks, 6))

        let data = try await provider.readPlainRange(itemID: "item", range: 0 ..< mib)
        XCTAssertEqual(data.count, Int(mib))
        let reads = await base.readRanges
        // 이어 읽을 블록과 함께 파일 끝 블록(11)도 첫 읽기에서 동시에 선조회됩니다.
        let expectedBlocks = (0 ..< Int64(aheadBlocks)) + [11]
        XCTAssertEqual(
            reads.map(\.lowerBound).sorted(),
            expectedBlocks.map { $0 * mib }.sorted()
        )
    }

    func testReadAfterSeekPrefetchesAheadWithoutPreviousBlock() async throws {
        let base = GatedProvider(fileSize: 16 * mib)
        let provider = ReadAheadMediaDataProvider(cache: BlockCachingMediaDataProvider(base: base))
        // 시크 직후처럼 블록 9를 읽은 적이 없이 블록 10부터 읽습니다.
        await base.setGate(4)

        let data = try await provider.readPlainRange(itemID: "item", range: 10 * mib ..< 11 * mib)
        XCTAssertEqual(data.count, Int(mib))
        let reads = await base.readRanges
        let aheadBlocks = Int(ReadAheadMediaDataProvider.readAheadByteCount / mib) + 1
        let expectedEnd = Swift.min(Int64(16), 11 + Int64(aheadBlocks) - 1)
        // 시크한 위치부터 미리 받는 블록과 첫 읽기의 HEAD/TAIL 블록(0, 1, 15)을 함께 받습니다.
        let seekBlocks = Array(10 ..< expectedEnd)
        XCTAssertEqual(
            reads.map(\.lowerBound).sorted(),
            ([0, 1] + seekBlocks).map { $0 * mib }.sorted()
        )
    }

    func testSmallProbeReadPrefetchesFirstAndLastBlocksTogether() async throws {
        let base = GatedProvider(fileSize: 12 * mib)
        let provider = ReadAheadMediaDataProvider(cache: BlockCachingMediaDataProvider(base: base))
        // 첫 블록과 마지막 블록이 함께 도착해야 응답합니다(하나씩 받으면 시간 초과).
        await base.setGate(3)

        // `bytes=0-1` 같은 작은 탐침 요청은 목차(moov)를 위해 파일 끝 블록도 동시에 받습니다.
        let probe = try await provider.readPlainRange(itemID: "item", range: 0 ..< 2)
        XCTAssertEqual(probe.count, 2)
        let openingReads = await base.readRanges
        XCTAssertEqual(openingReads.map(\.lowerBound).sorted(), [0, mib, 11 * mib])

        // 탐침 직후 파일 끝 목차를 읽어도 추가 왕복이 없습니다.
        let tail = try await provider.readPlainRange(
            itemID: "item", range: 11 * mib ..< 11 * mib + 64
        )
        XCTAssertEqual(tail.count, 64)
        let readsAfterTail = await base.readRanges
        XCTAssertEqual(readsAfterTail.count, 3)

        // 이어 읽기용 미리 받기(2~10블록)는 시작하지 않습니다.
        try await Task.sleep(nanoseconds: 100_000_000)
        let reads = await base.readRanges
        XCTAssertEqual(reads.map(\.lowerBound).sorted(), [0, mib, 11 * mib])
    }

    func testMultiBlockReadFetchesBlocksConcurrently() async throws {
        let base = GatedProvider(fileSize: 10 * mib)
        let cache = BlockCachingMediaDataProvider(base: base)
        // 요청 블록 2·3·4와 첫 읽기의 HEAD/TAIL 블록(0·1·9)이 함께 도착해야 응답합니다.
        // 차례로 읽으면 여기서 멈춥니다.
        await base.setGate(6)

        let data = try await cache.readPlainRange(itemID: "item", range: 2 * mib ..< 5 * mib)
        XCTAssertEqual(data.count, Int(3 * mib))
        XCTAssertEqual(data[data.startIndex], 2)
        XCTAssertEqual(data[data.startIndex + Int(mib)], 3)
        XCTAssertEqual(data[data.startIndex + Int(2 * mib)], 4)
        let reads = await base.readRanges
        XCTAssertEqual(
            reads.map(\.lowerBound).sorted(),
            [0, mib, 2 * mib, 3 * mib, 4 * mib, 9 * mib]
        )
    }

    func testPrepareForThumbnailFetchesInitialBlocksConcurrently() async throws {
        let base = GatedProvider(fileSize: 10 * mib)
        let cache = BlockCachingMediaDataProvider(base: base)
        // HEAD 두 블록과 TAIL 한 블록이 함께 도착해야 응답합니다.
        await base.setGate(3)

        let size = try await cache.prepareForThumbnail(itemID: "item")
        XCTAssertEqual(size, 10 * mib)
        let reads = await base.readRanges
        XCTAssertEqual(reads.map(\.lowerBound).sorted(), [0, mib, 9 * mib])
    }
}
