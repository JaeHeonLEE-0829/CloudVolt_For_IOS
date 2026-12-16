@testable import CloudVaultApp
import XCTest

/// 썸네일 캐시가 같은 요청을 합치는지 확인합니다(이슈 #12).
final class AppThumbnailCacheTests: XCTestCase {
    private actor Counter {
        private(set) var value = 0

        func increment() {
            value += 1
        }
    }

    func testConcurrentRequestsBuildOnce() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = AppThumbnailCache(directory: directory)
        let counter = Counter()
        let expected = Data([1, 2, 3])

        let results = try await withThrowingTaskGroup(of: Data?.self) { group in
            for _ in 0 ..< 5 {
                group.addTask {
                    try await cache.thumbnail(forKey: "same") {
                        await counter.increment()
                        try await Task.sleep(for: .milliseconds(200))
                        return expected
                    }
                }
            }
            var results: [Data?] = []
            for try await result in group {
                results.append(result)
            }
            return results
        }

        XCTAssertEqual(results, Array(repeating: expected, count: 5))
        let buildCount = await counter.value
        XCTAssertEqual(buildCount, 1)
    }
}
