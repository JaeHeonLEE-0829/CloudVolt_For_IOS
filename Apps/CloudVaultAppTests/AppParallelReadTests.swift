@testable import CloudVaultApp
import VaultMedia
import XCTest

/// 원본을 나눠 받아도 순서대로 이어 붙는지 확인합니다.
final class AppParallelReadTests: XCTestCase {
    /// 앞 구간일수록 늦게 도착하는 원본입니다.
    private struct SlowStartProvider: MediaDataProvider {
        let data: Data
        var missingByteCount = 0
        var extraDelayMilliseconds = 0

        func plainSize(itemID _: String) async throws -> Int64 {
            Int64(data.count)
        }

        func readPlainRange(itemID _: String, range: Range<Int64>) async throws -> Data {
            let chunkIndex = Int(range.lowerBound / MediaViewerLimits.readChunkByteCount)
            try await Task.sleep(for: .milliseconds(extraDelayMilliseconds + max(0, 100 - chunkIndex * 30)))
            return data.subdata(in: Int(range.lowerBound) ..< Int(range.upperBound) - missingByteCount)
        }
    }

    private static let source: Data = {
        var data = Data(count: Int(MediaViewerLimits.readChunkByteCount) * 10 + 123)
        for index in stride(from: 0, to: data.count, by: 4_096) {
            data[index] = UInt8(truncatingIfNeeded: index / 4_096 &* 31)
        }
        return data
    }()

    func testChunksArrivingOutOfOrderAreAssembledInOrder() async throws {
        let provider = SlowStartProvider(data: Self.source)
        let size = Int64(Self.source.count)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }

        let memory = try await AppServiceIntegration.readPlain(provider: provider, itemID: "item", byteCount: size)
        XCTAssertTrue(memory == Self.source)
        try await AppServiceIntegration.writePlainFile(
            provider: provider,
            itemID: "item",
            plainSize: size,
            destination: url
        )
        XCTAssertTrue(try Data(contentsOf: url) == Self.source)
    }

    /// 사진 앱 저장을 도중에 취소하면 남은 구간을 기다리지 않고 바로 멈춰야 합니다.
    func testCancellingWriteStopsRightAwayWithCancellation() async throws {
        let provider = SlowStartProvider(data: Self.source, extraDelayMilliseconds: 5_000)
        let size = Int64(Self.source.count)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }

        let started = Date()
        let copy = Task {
            try await AppServiceIntegration.writePlainFile(provider: provider, itemID: "item", plainSize: size, destination: url)
        }
        try await Task.sleep(for: .milliseconds(50))
        copy.cancel()
        do {
            try await copy.value
            XCTFail("취소한 복사를 끝까지 한 것으로 처리했습니다.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        // 남은 구간(5초)을 기다리지 않았는지만 봅니다. 느린 시험 기기에서도 흔들리지 않게 넉넉히 둡니다.
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    func testShortChunkFailsInsteadOfLeavingAHole() async {
        let provider = SlowStartProvider(data: Self.source, missingByteCount: 1)
        do {
            _ = try await AppServiceIntegration.readPlain(
                provider: provider,
                itemID: "item",
                byteCount: Int64(Self.source.count)
            )
            XCTFail("덜 받은 파일을 성공으로 처리했습니다.")
        } catch {}
    }
}
