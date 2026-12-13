import Foundation
@testable import VaultMedia
import XCTest

/// 블록 단위 패턴 데이터를 공급하고 읽기 구간을 기록하는 가짜 공급자입니다.
/// 각 블록은 블록 인덱스 값으로 채워져 조립 결과를 눈으로 검증할 수 있습니다.
private actor FakeMediaDataProvider: MediaDataProvider {
    private let fileSize: Int64
    private(set) var readRanges: [Range<Int64>] = []

    init(fileSize: Int64) {
        self.fileSize = fileSize
    }

    func plainSize(itemID _: String) async throws -> Int64 {
        fileSize
    }

    func readPlainRange(itemID _: String, range: Range<Int64>) async throws -> Data {
        readRanges.append(range)
        let blockSize: Int64 = 1_024 * 1_024
        var data = Data()
        var offset = range.lowerBound
        while offset < range.upperBound {
            let blockIndex = offset / blockSize
            let chunkEnd = min(range.upperBound, (blockIndex + 1) * blockSize)
            data.append(
                Data(repeating: UInt8(blockIndex % 251), count: Int(chunkEnd - offset))
            )
            offset = chunkEnd
        }
        return data
    }
}

final class BlockCacheAndThumbnailTests: XCTestCase {
    private let mib: Int64 = 1_024 * 1_024

    func testPreparePrimesHeadAndTailBlocksOnly() async throws {
        let base = FakeMediaDataProvider(fileSize: 10 * mib)
        let provider = BlockCachingMediaDataProvider(base: base)

        let size = try await provider.prepareForThumbnail(itemID: "item")
        XCTAssertEqual(size, 10 * mib)
        // HEAD 2블록(0, 1) + TAIL 1블록(9)만 먼저 받습니다.
        let reads = await base.readRanges
        XCTAssertEqual(reads, [0 ..< mib, mib ..< 2 * mib, 9 * mib ..< 10 * mib])
        let cachedCount = await provider.cachedBlockCount
        XCTAssertEqual(cachedCount, 3)
        let cachedBytes = await provider.cachedByteCount
        XCTAssertEqual(cachedBytes, 3 * mib)
    }

    func testReadRangeAssemblesAcrossBlocksAndCaches() async throws {
        let base = FakeMediaDataProvider(fileSize: 10 * mib)
        let provider = BlockCachingMediaDataProvider(base: base)

        // 블록 경계를 걸치는 구간을 읽으면 두 블록을 받아 조립합니다.
        let range = (mib - 4) ..< (mib + 4)
        let data = try await provider.readPlainRange(itemID: "item", range: range)
        XCTAssertEqual([UInt8](data), [0, 0, 0, 0, 1, 1, 1, 1])
        var reads = await base.readRanges
        XCTAssertEqual(reads.count, 2)

        // 같은 구간을 다시 읽으면 캐시에서 공급해 원본 읽기가 늘지 않습니다.
        let again = try await provider.readPlainRange(itemID: "item", range: range)
        XCTAssertEqual(again, data)
        reads = await base.readRanges
        XCTAssertEqual(reads.count, 2)
    }

    func testReadRangeClampsToFileEnd() async throws {
        let base = FakeMediaDataProvider(fileSize: 2 * mib + 10)
        let provider = BlockCachingMediaDataProvider(base: base)

        let data = try await provider.readPlainRange(
            itemID: "item", range: (2 * mib) ..< (99 * mib)
        )
        XCTAssertEqual(data.count, 10)
        XCTAssertEqual([UInt8](data), [UInt8](repeating: 2, count: 10))

        let empty = try await provider.readPlainRange(
            itemID: "item", range: (99 * mib) ..< (100 * mib)
        )
        XCTAssertTrue(empty.isEmpty)
    }

    func testBlockCacheEvictsBeyondCapacity() async throws {
        let base = FakeMediaDataProvider(fileSize: 10 * mib)
        // 상한 2MB: 블록 3개째부터 오래된 블록이 축출됩니다.
        let provider = BlockCachingMediaDataProvider(
            base: base, capacityByteCount: 2 * mib
        )
        for block in 0 ..< 5 {
            let start = Int64(block) * mib
            _ = try await provider.readPlainRange(
                itemID: "item", range: start ..< (start + 1)
            )
            let cachedBytes = await provider.cachedByteCount
            XCTAssertLessThanOrEqual(cachedBytes, 2 * mib)
        }
        // 가장 최근 블록은 남아 있고, 처음 블록은 축출됐습니다.
        let recentCached = await provider.isBlockCached(itemID: "item", blockIndex: 4)
        XCTAssertTrue(recentCached)
        let firstCached = await provider.isBlockCached(itemID: "item", blockIndex: 0)
        XCTAssertFalse(firstCached)

        await provider.removeAllCachedBlocks()
        let cachedBytes = await provider.cachedByteCount
        XCTAssertEqual(cachedBytes, 0)
    }

    func testThumbnailTargetSeconds() {
        // 기본 10% 지점입니다.
        XCTAssertEqual(
            VideoThumbnailPosition.targetSeconds(durationSeconds: 100, fraction: 0.1),
            10
        )
        // 비율 1.0이면 끝에서 조금 앞당깁니다.
        XCTAssertEqual(
            VideoThumbnailPosition.targetSeconds(durationSeconds: 100, fraction: 1),
            99.5
        )
        XCTAssertEqual(
            VideoThumbnailPosition.targetSeconds(durationSeconds: 0.4, fraction: 1),
            0.2
        )
        // 라이브·길이 미상은 추출할 수 없습니다.
        XCTAssertNil(VideoThumbnailPosition.targetSeconds(durationSeconds: 0, fraction: 0.1))
        XCTAssertNil(
            VideoThumbnailPosition.targetSeconds(durationSeconds: .infinity, fraction: 0.1)
        )
        XCTAssertNil(VideoThumbnailPosition.targetSeconds(durationSeconds: .nan, fraction: 0.1))
    }

    func testThumbnailServiceFallbackDecision() async throws {
        XCTAssertTrue(VideoThumbnailService.requiresFallback(fileName: "영화.MKV"))
        XCTAssertTrue(VideoThumbnailService.requiresFallback(fileName: "a.avi"))
        XCTAssertTrue(VideoThumbnailService.requiresFallback(fileName: "a.wmv"))
        XCTAssertTrue(VideoThumbnailService.requiresFallback(fileName: "a.flv"))
        XCTAssertFalse(VideoThumbnailService.requiresFallback(fileName: "a.mp4"))
        XCTAssertFalse(VideoThumbnailService.requiresFallback(fileName: "a.mov"))

        // 폴백 형식은 블록을 받기 전에 한국어 오류로 막습니다.
        let base = FakeMediaDataProvider(fileSize: 10 * mib)
        let service = VideoThumbnailService(provider: base)
        do {
            _ = try await service.prepare(itemID: "item", fileName: "영화.mkv")
            XCTFail("폴백 형식은 오류를 던져야 합니다")
        } catch let error as PlaybackError {
            XCTAssertEqual(error.errorDescription, "이 형식은 아직 재생할 수 없어요.")
        }
        let reads = await base.readRanges
        XCTAssertTrue(reads.isEmpty)

        // AVFoundation 형식은 HEAD/TAIL 블록을 확보합니다.
        let size = try await service.prepare(itemID: "item", fileName: "영화.mp4")
        XCTAssertEqual(size, 10 * mib)
        let cachedCount = await service.blockCachingProvider.cachedBlockCount
        XCTAssertEqual(cachedCount, 3)
    }
}
