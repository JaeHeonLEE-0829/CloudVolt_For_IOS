import DriveClient
import Foundation
import VaultCore
import XCTest

final class TransferModelTests: XCTestCase {
    func testKoreanTitlesAndPerfLevels() {
        XCTAssertEqual(TransferDirection.upload.koreanTitle, "업로드")
        XCTAssertEqual(TransferDirection.download.koreanTitle, "다운로드")
        XCTAssertEqual(TransferPerfLevel.normal.koreanTitle, "보통")
        XCTAssertEqual(TransferPerfLevel.fast.koreanTitle, "빠르게")
        XCTAssertEqual(TransferPerfLevel.max.koreanTitle, "최대")
        XCTAssertEqual(TransferPerfLevel.normal.maxConcurrentTransfers, 2)
        XCTAssertEqual(TransferPerfLevel.fast.maxConcurrentTransfers, 4)
        XCTAssertEqual(TransferPerfLevel.max.maxConcurrentTransfers, 8)
        for level in TransferPerfLevel.allCases {
            XCTAssertEqual(level.chunkByteCount % (256 * 1_024), 0)
        }
        XCTAssertEqual(TransferConflictPolicy.replace.koreanTitle, "덮어쓰기")
        XCTAssertEqual(TransferConflictPolicy.skip.koreanTitle, "건너뛰기")
        XCTAssertEqual(TransferConflictPolicy.keepBoth.koreanTitle, "둘 다 유지")
        XCTAssertEqual(TransferBatchState.waitingQuota.koreanTitle, "할당량 대기 중")
        XCTAssertEqual(TransferItemState.asking.koreanTitle, "확인 필요")
        XCTAssertTrue(TransferPriority.low < TransferPriority.normal)
        XCTAssertTrue(TransferPriority.normal < TransferPriority.high)
    }

    func testItemNormalizesNameToNFC() {
        let decomposed = "한글.txt".decomposedStringWithCanonicalMapping
        let item = TransferItem(batchID: "b", direction: .upload, name: decomposed)
        XCTAssertEqual(item.name, "한글.txt")
        XCTAssertEqual(item.relativePath, "한글.txt")
        XCTAssertEqual(item.progress, 0)
    }

    func testBatchActiveItemsCappedAt32() {
        let items = (0 ..< 40).map {
            makeTransferItem(id: "item-\($0)", state: .running)
        }
        let batch = makeTransferBatch(items: items)
        XCTAssertEqual(batch.activeItems.count, 32)
        XCTAssertEqual(batch.totalBytes, 4_000)
    }

    func testFailureMappingFromDriveError() {
        XCTAssertEqual(TransferFailure(driveError: .networkUnavailable), .offline)
        if case .retryable = TransferFailure(driveError: .transportFailed(code: -1_200)) {
        } else {
            XCTFail("transportFailed는 재시도 대상이어야 합니다")
        }
        if case let .retryable(message) = TransferFailure(driveError: .connectionInterrupted) {
            XCTAssertTrue(message.contains("중간에 끊겼"))
        } else {
            XCTFail("연결 끊김은 offline이 아닌 retryable이어야 합니다.")
        }
        XCTAssertEqual(
            TransferFailure(driveError: .rateLimited(retryAfterSeconds: 9)),
            .quota(retryAfterSeconds: 9)
        )
        if case let .retryable(message) = TransferFailure(
            driveError: .serverError(statusCode: 500, retryAfterSeconds: nil)
        ) {
            XCTAssertTrue(message.contains("서버"))
        } else {
            XCTFail("서버 오류는 retryable이어야 합니다.")
        }
        if case .fatal = TransferFailure(driveError: .unauthorized) {
            // 예상한 분류입니다.
        } else {
            XCTFail("인증 오류는 fatal이어야 합니다.")
        }
        if case .fatal = TransferFailure(driveError: .storageQuotaExceeded) {
            // 예상한 분류입니다.
        } else {
            XCTFail("저장 공간 부족은 fatal이어야 합니다.")
        }
    }
}

final class TransferETAEstimatorTests: XCTestCase {
    func testExponentialMovingAverageSpeedAndETA() {
        var estimator = TransferETAEstimator(alpha: 0.2)
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertNil(estimator.speedBytesPerSecond)
        XCTAssertNil(estimator.etaSeconds(remainingBytes: 100))
        estimator.record(transferredBytes: 0, at: start)
        estimator.record(transferredBytes: 1_000, at: start.addingTimeInterval(1))
        XCTAssertEqual(estimator.speedBytesPerSecond ?? 0, 1_000, accuracy: 0.001)
        estimator.record(transferredBytes: 3_000, at: start.addingTimeInterval(2))
        // 순간 속도 2000, EMA = 0.2*2000 + 0.8*1000 = 1200
        XCTAssertEqual(estimator.speedBytesPerSecond ?? 0, 1_200, accuracy: 0.001)
        XCTAssertEqual(estimator.etaSeconds(remainingBytes: 1_200) ?? -1, 1, accuracy: 0.001)
        XCTAssertEqual(estimator.etaSeconds(remainingBytes: 0), 0)
    }
}

final class TransferRateLimiterTests: XCTestCase {
    func testTokenBucketWithOneSecondBurst() {
        var limiter = TransferRateLimiter(bytesPerSecond: 1_000)
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(limiter.reserve(bytes: 500, now: start), 0, accuracy: 0.001)
        XCTAssertEqual(limiter.reserve(bytes: 500, now: start), 0, accuracy: 0.001)
        XCTAssertEqual(limiter.reserve(bytes: 1_000, now: start), 1, accuracy: 0.001)
        // 1초 뒤 토큰이 1000개 차올라 빚을 갚고, 500개를 더 예약하면 0.5초 대기합니다.
        XCTAssertEqual(limiter.reserve(bytes: 500, now: start.addingTimeInterval(1)), 0.5, accuracy: 0.001)
    }

    func testUnlimitedLimiterNeverWaits() {
        var limiter = TransferRateLimiter(bytesPerSecond: nil)
        XCTAssertEqual(limiter.reserve(bytes: 10_000_000, now: Date()), 0)
    }

    func testRateLimitGateSleepsAndSetLimit() async {
        let recorder = SleepRecorder()
        let fixedDate = Date(timeIntervalSince1970: 1_000)
        let clock = FixedBrowserClock(date: fixedDate)
        let gate = TransferRateLimitGate(bytesPerSecond: 1_000, clock: clock) { delay in
            await recorder.record(delay)
        }
        await gate.acquire(bytes: 1_000)
        await gate.acquire(bytes: 1_000)
        var delays = await recorder.delays
        XCTAssertEqual(delays, [1])
        await gate.setLimit(nil)
        await gate.acquire(bytes: 10_000_000)
        delays = await recorder.delays
        XCTAssertEqual(delays, [1])
    }
}

struct FixedBrowserClock: BrowserClock {
    let date: Date

    func now() -> Date {
        date
    }
}

final class TransferBackoffPolicyTests: XCTestCase {
    func testExponentialBackoffWithJitter() {
        let policy = TransferBackoffPolicy(baseDelay: 2, maxDelay: 10, maxAttempts: 5)
        XCTAssertEqual(policy.delay(attempt: 1, retryAfter: nil, jitterUnit: 0.5), 2, accuracy: 0.001)
        XCTAssertEqual(policy.delay(attempt: 2, retryAfter: nil, jitterUnit: 0.5), 4, accuracy: 0.001)
        XCTAssertEqual(policy.delay(attempt: 3, retryAfter: nil, jitterUnit: 0), 6, accuracy: 0.001)
        XCTAssertEqual(policy.delay(attempt: 3, retryAfter: nil, jitterUnit: 1), 10, accuracy: 0.001)
        XCTAssertEqual(policy.delay(attempt: 10, retryAfter: nil, jitterUnit: 0.5), 10, accuracy: 0.001)
    }

    func testRetryAfterIsRespected() {
        let policy = TransferBackoffPolicy(baseDelay: 1, maxDelay: 60, maxAttempts: 5)
        XCTAssertEqual(policy.delay(attempt: 1, retryAfter: 30, jitterUnit: 0), 30, accuracy: 0.001)
        XCTAssertEqual(policy.delay(attempt: 1, retryAfter: 0.1, jitterUnit: 0.5), 1, accuracy: 0.001)
    }
}

final class JSONTransferQueueStoreTests: XCTestCase {
    func testSaveAndLoadRoundTripCreatesDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("transfer-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONTransferQueueStore(fileURL: directory.appendingPathComponent("nested/queue.json"))

        let missing = try await store.load()
        XCTAssertNil(missing)

        let snapshot = TransferQueueSnapshot(
            batches: [makeTransferBatch(items: [makeTransferItem(id: "a")])],
            perfLevel: .max,
            uploadLimitBytesPerSecond: 2_048,
            downloadLimitBytesPerSecond: nil,
            isPaused: true
        )
        try await store.save(snapshot)
        let loaded = try await store.load()
        XCTAssertEqual(loaded, snapshot)
    }
}
