@testable import CloudVaultApp
import DriveClient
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

    /// 연결이 끊겨 못 만든 썸네일은 바로 다시 만들고, 파일 탓인 실패만 잠시 미룹니다.
    func testConnectionFailureIsRetriedImmediately() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = AppThumbnailCache(directory: directory)
        let failures: [(key: String, error: DriveError, retried: Data?)] = [
            ("offline", .networkUnavailable, Data([1])),
            ("missing", .notFound, nil),
        ]
        for (key, error, retried) in failures {
            _ = try? await cache.thumbnail(forKey: key) { throw error }
            let result = try await cache.thumbnail(forKey: key) { Data([1]) }
            XCTAssertEqual(result, retried)
        }
    }

    /// 느린 동영상이 자리를 다 차지해도 작은 사진은 바로 만들고, 한꺼번에 몰리면 속도를 늦춥니다.
    func testSlowVideosDoNotBlockPhotosAndBurstIsLimited() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = AppThumbnailCache(directory: directory)
        let videos = (0 ..< 5).map { index in
            Task {
                try await cache.thumbnail(forKey: "video-\(index)", lane: .heavy) {
                    try await Task.sleep(for: .seconds(60))
                    return Data([1])
                }
            }
        }
        defer { videos.forEach { $0.cancel() } }
        try await Task.sleep(for: .milliseconds(200))

        func buildPhotos(_ range: Range<Int>) async throws -> Duration {
            try await ContinuousClock().measure {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for index in range {
                        group.addTask {
                            _ = try await cache.thumbnail(forKey: "photo-\(index)") { Data([2]) }
                        }
                    }
                    try await group.waitForAll()
                }
            }
        }

        let first = try await buildPhotos(0 ..< 30)
        XCTAssertLessThan(first, .seconds(1))
        let second = try await buildPhotos(30 ..< 50)
        XCTAssertGreaterThan(second, .seconds(1))
    }

    func testTrimDeletesOldestFirst() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 0 ..< 4 {
            let url = directory.appendingPathComponent("\(index).jpg")
            try Data(count: 100).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: Double(index))],
                ofItemAtPath: url.path
            )
        }

        AppThumbnailCache.trim(directory: directory, toByteCount: 400)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 4)
        AppThumbnailCache.trim(directory: directory, toByteCount: 300)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(),
            ["2.jpg", "3.jpg"]
        )
    }
}
