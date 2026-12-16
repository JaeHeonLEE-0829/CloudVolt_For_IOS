import Foundation
@testable import VaultMedia
import XCTest

/// 요청 `gateCount`개가 함께 도착해야 응답하는 공급자입니다.
/// 하나씩 차례로 받으면 시간 초과 오류가 나므로 동시에 받는지 확인할 수 있습니다.
private actor GatedProvider: MediaDataProvider {
    private let fileSize: Int64
    private let gateCount: Int
    private(set) var readRanges: [Range<Int64>] = []

    init(fileSize: Int64, gateCount: Int) {
        self.fileSize = fileSize
        self.gateCount = gateCount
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
        let base = GatedProvider(fileSize: 5 * mib, gateCount: 5)
        let provider = ReadAheadMediaDataProvider(cache: BlockCachingMediaDataProvider(base: base))

        // 첫 2바이트만 요청해도 뒤 4블록까지 함께 받기 시작합니다.
        let probe = try await provider.readPlainRange(itemID: "item", range: 0 ..< 2)
        XCTAssertEqual([UInt8](probe), [0, 0])

        // 미리 받은 블록을 읽으면 같은 블록을 다시 요청하지 않습니다.
        for index in 0 ..< Int64(5) {
            let block = try await provider.readPlainRange(
                itemID: "item", range: index * mib ..< (index + 1) * mib
            )
            XCTAssertEqual(block, Data(repeating: UInt8(index), count: Int(mib)))
        }
        let reads = await base.readRanges
        XCTAssertEqual(
            reads.map(\.lowerBound).sorted(),
            (0 ..< Int64(5)).map { $0 * mib }
        )
    }
}
