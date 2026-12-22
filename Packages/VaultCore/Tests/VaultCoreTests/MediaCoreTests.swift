// swiftlint:disable type_body_length
import Foundation
import VaultCore
import XCTest

final class MediaCoreTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)
    private let mib: Int64 = 1_024 * 1_024

    private func at(_ seconds: TimeInterval) -> Date {
        base.addingTimeInterval(seconds)
    }

    // MARK: - 렌디션·용량

    func testRenditionFitting() {
        XCTAssertEqual(ThumbnailRenditionSize.fitting(targetPixelSize: 1), .small)
        XCTAssertEqual(ThumbnailRenditionSize.fitting(targetPixelSize: 64), .small)
        XCTAssertEqual(ThumbnailRenditionSize.fitting(targetPixelSize: 65), .medium)
        XCTAssertEqual(ThumbnailRenditionSize.fitting(targetPixelSize: 512), .primary)
        XCTAssertEqual(ThumbnailRenditionSize.fitting(targetPixelSize: 513), .largePreview)
        XCTAssertEqual(ThumbnailRenditionSize.fitting(targetPixelSize: 4_096), .largePreview)
        XCTAssertTrue(ThumbnailRenditionSize.largePreview.isLargePreview)
        XCTAssertFalse(ThumbnailRenditionSize.primary.isLargePreview)
    }

    func testThumbnailCacheCapacity() {
        XCTAssertEqual(ThumbnailCacheCapacity.default, .gigabytes2)
        XCTAssertEqual(ThumbnailCacheCapacity.gigabytes1.byteCount, 1_024 * 1_024 * 1_024)
        XCTAssertEqual(ThumbnailCacheCapacity.gigabytes8.rawValue, 8)
        XCTAssertEqual(ThumbnailCacheCapacity.gigabytes4.koreanTitle, "4GB")
    }

    // MARK: - 썸네일 LRU

    private func thumbEntry(
        _ id: String,
        _ rendition: ThumbnailRenditionSize = .primary,
        bytes: Int64,
        accessedAt seconds: TimeInterval
    ) -> ThumbnailCacheEntry {
        ThumbnailCacheEntry(
            itemID: id,
            rendition: rendition,
            byteCount: bytes,
            createdAt: at(seconds),
            lastAccessAt: at(seconds)
        )
    }

    func testThumbnailLRUEvictsToNinetyPercent() {
        // 상한 1GB의 90% = 약 921.6MiB. 400MiB 두 개는 들어가고 세 번째에서 가장 오래된 것이 나갑니다.
        var cache = ThumbnailLRUCache(capacity: .gigabytes1)
        XCTAssertTrue(cache.insert(thumbEntry("a", bytes: 400 * mib, accessedAt: 0)).isEmpty)
        XCTAssertTrue(cache.insert(thumbEntry("b", bytes: 400 * mib, accessedAt: 10)).isEmpty)
        let evicted = cache.insert(thumbEntry("c", bytes: 400 * mib, accessedAt: 20))
        XCTAssertEqual(evicted.map(\.itemID), ["a"])
        XCTAssertEqual(cache.totalByteCount, 800 * mib)
        XCTAssertLessThanOrEqual(cache.usageFraction(), 0.9)
    }

    func testThumbnailLRUAccessRefreshesOrder() {
        var cache = ThumbnailLRUCache(capacity: .gigabytes1)
        cache.insert(thumbEntry("a", bytes: 400 * mib, accessedAt: 0))
        cache.insert(thumbEntry("b", bytes: 400 * mib, accessedAt: 10))
        XCTAssertNotNil(cache.access(itemID: "a", rendition: .primary, at: at(30)))
        XCTAssertNil(cache.access(itemID: "없는항목", rendition: .primary, at: at(30)))
        let evicted = cache.insert(thumbEntry("c", bytes: 400 * mib, accessedAt: 40))
        XCTAssertEqual(evicted.map(\.itemID), ["b"])
    }

    func testThumbnailLRULargePreviewCappedAtHalf() {
        // 큰 미리보기는 전체 상한(1GB)의 50% = 512MiB까지만 허용됩니다.
        var cache = ThumbnailLRUCache(capacity: .gigabytes1)
        XCTAssertTrue(cache.insert(thumbEntry("a", .largePreview, bytes: 300 * mib, accessedAt: 0)).isEmpty)
        // 전체 사용량(600MiB)은 90% 아래지만 큰 미리보기 상한을 넘어 오래된 큰 미리보기가 나갑니다.
        let evicted = cache.insert(thumbEntry("b", .largePreview, bytes: 300 * mib, accessedAt: 10))
        XCTAssertEqual(evicted.map(\.itemID), ["a"])
        XCTAssertEqual(cache.largePreviewByteCount, 300 * mib)
        // 일반 렌디션은 큰 미리보기 상한의 영향을 받지 않습니다.
        XCTAssertTrue(cache.insert(thumbEntry("c", .primary, bytes: 300 * mib, accessedAt: 20)).isEmpty)
    }

    func testThumbnailLRURemoveAndReplace() {
        var cache = ThumbnailLRUCache()
        cache.insert(thumbEntry("a", .small, bytes: 100, accessedAt: 0))
        cache.insert(thumbEntry("a", .primary, bytes: 200, accessedAt: 0))
        cache.insert(thumbEntry("a", .primary, bytes: 250, accessedAt: 5)) // 같은 키 교체
        XCTAssertEqual(cache.entries.count, 2)
        XCTAssertEqual(cache.totalByteCount, 350)
        cache.remove(itemID: "a")
        XCTAssertTrue(cache.entries.isEmpty)
        cache.insert(thumbEntry("b", bytes: 100, accessedAt: 0))
        cache.removeAll()
        XCTAssertEqual(cache.totalByteCount, 0)
    }

    // MARK: - 요청 큐

    func testQueuePriorityAndFIFOOrder() {
        var queue = ThumbnailRequestQueue()
        queue.enqueue(ThumbnailRequest(itemID: "prefill", rendition: .small, priority: .prefill, enqueuedAt: at(0)))
        queue.enqueue(ThumbnailRequest(itemID: "normal1", rendition: .small, priority: .normal, enqueuedAt: at(5)))
        queue.enqueue(ThumbnailRequest(itemID: "normal2", rendition: .small, priority: .normal, enqueuedAt: at(3)))
        queue.wantNow(itemID: "visible", rendition: .medium, at: at(9))

        XCTAssertEqual(queue.count, 4)
        XCTAssertEqual(queue.peek()?.itemID, "visible")
        XCTAssertEqual(queue.next()?.itemID, "visible")
        XCTAssertEqual(queue.next()?.itemID, "normal2") // 같은 우선순위는 등록 순
        XCTAssertEqual(queue.next()?.itemID, "normal1")
        XCTAssertEqual(queue.next()?.itemID, "prefill")
        XCTAssertTrue(queue.isEmpty)
        XCTAssertNil(queue.next())
    }

    func testQueueDuplicatePromotesKeepingAttempt() {
        var queue = ThumbnailRequestQueue()
        queue.enqueue(ThumbnailRequest(
            itemID: "a", rendition: .primary, priority: .prefill, enqueuedAt: at(0), attempt: 2
        ))
        // 낮은 우선순위로 다시 넣어도 강등되지 않고 시도 횟수가 유지됩니다.
        queue.enqueue(ThumbnailRequest(
            itemID: "a", rendition: .primary, priority: .demoted, enqueuedAt: at(10), attempt: 0
        ))
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(queue.peek()?.priority, .prefill)
        XCTAssertEqual(queue.peek()?.attempt, 2)
        XCTAssertEqual(queue.peek()?.enqueuedAt, at(0))

        queue.wantNow(itemID: "a", rendition: .primary, at: at(20))
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(queue.peek()?.priority, .wantNow)
        XCTAssertEqual(queue.peek()?.attempt, 2)
    }

    func testQueueDemoteAndCancel() {
        var queue = ThumbnailRequestQueue()
        queue.enqueue(ThumbnailRequest(itemID: "a", rendition: .small, priority: .normal, enqueuedAt: at(0)))
        queue.enqueue(ThumbnailRequest(itemID: "a", rendition: .primary, priority: .wantNow, enqueuedAt: at(0)))
        queue.enqueue(ThumbnailRequest(itemID: "b", rendition: .small, priority: .prefill, enqueuedAt: at(0)))

        queue.demote(itemID: "a")
        XCTAssertEqual(queue.next()?.itemID, "b") // 강등된 a보다 프리필이 먼저
        queue.cancel(itemID: "a")
        XCTAssertTrue(queue.isEmpty)
    }

    // MARK: - 백오프·음성 캐시

    func testBackoffExponentialAndRetryAfter() {
        let policy = ThumbnailBackoffPolicy(baseDelay: 2, maxDelay: 300)
        XCTAssertEqual(policy.delay(forAttempt: 0), 2)
        XCTAssertEqual(policy.delay(forAttempt: 1), 4)
        XCTAssertEqual(policy.delay(forAttempt: 3), 16)
        XCTAssertEqual(policy.delay(forAttempt: 100), 300) // 상한
        XCTAssertEqual(policy.delay(forAttempt: 0, retryAfter: 60), 60) // Retry-After 우선
        XCTAssertEqual(policy.delay(forAttempt: 5, retryAfter: 1), 64) // 계산값보다 짧게는 안 감
        XCTAssertEqual(policy.delay(forAttempt: 0, retryAfter: 9_999), 300)
    }

    func testRateLimitBackoffState() {
        var state = RateLimitBackoffState(policy: ThumbnailBackoffPolicy(baseDelay: 2, maxDelay: 300))
        XCTAssertTrue(state.canRequest(now: base))
        let unblock = state.recordRateLimit(now: base)
        XCTAssertEqual(unblock, at(2))
        XCTAssertFalse(state.canRequest(now: at(1)))
        XCTAssertTrue(state.canRequest(now: at(2)))

        let second = state.recordRateLimit(now: at(2), retryAfter: 30)
        XCTAssertEqual(second, at(32))
        XCTAssertEqual(state.consecutiveRateLimits, 2)

        state.recordSuccess()
        XCTAssertEqual(state.consecutiveRateLimits, 0)
        XCTAssertNil(state.blockedUntil)
        XCTAssertTrue(state.canRequest(now: at(3)))
    }

    func testNegativeThumbnailCache() {
        var cache = NegativeThumbnailCache(ttl: 3_600)
        cache.markFailed(itemID: "a", rendition: .primary, now: base)
        XCTAssertTrue(cache.isSuppressed(itemID: "a", rendition: .primary, now: at(3_599)))
        XCTAssertFalse(cache.isSuppressed(itemID: "a", rendition: .primary, now: at(3_600)))
        XCTAssertFalse(cache.isSuppressed(itemID: "a", rendition: .small, now: base))
        cache.clear(itemID: "a")
        XCTAssertFalse(cache.isSuppressed(itemID: "a", rendition: .primary, now: base))
    }

    // MARK: - 자격·폴더 미리보기

    func testImageEligibility() {
        let maxBytes = ImageThumbnailEligibility.maxByteCount
        XCTAssertEqual(
            ImageThumbnailEligibility.evaluate(byteCount: maxBytes, pixelWidth: 100, pixelHeight: 100),
            .eligible
        )
        XCTAssertEqual(
            ImageThumbnailEligibility.evaluate(byteCount: maxBytes + 1, pixelWidth: nil, pixelHeight: nil),
            .tooLargeBytes // 바이트 초과가 차원 미상보다 우선
        )
        XCTAssertEqual(
            ImageThumbnailEligibility.evaluate(byteCount: 100, pixelWidth: 10_000, pixelHeight: 10_000),
            .eligible // 정확히 1억 화소
        )
        XCTAssertEqual(
            ImageThumbnailEligibility.evaluate(byteCount: 100, pixelWidth: 10_001, pixelHeight: 10_000),
            .tooManyPixels
        )
        XCTAssertEqual(
            ImageThumbnailEligibility.evaluate(byteCount: 100, pixelWidth: nil, pixelHeight: 100),
            .unknownDimensions
        )
        XCTAssertEqual(
            ImageThumbnailEligibility.evaluate(byteCount: 100, pixelWidth: 0, pixelHeight: 100),
            .unknownDimensions
        )
    }

    func testFolderPreviewSelector() {
        func item(_ id: String, _ name: String, path: String, directory: Bool = false) -> VaultBrowserItem {
            VaultBrowserItem(id: id, name: name, isDirectory: directory, path: path)
        }
        let items = [
            item("1", "사진10.jpg", path: "/여행/사진10.jpg"),
            item("2", "사진2.jpg", path: "/여행/사진2.jpg"),
            item("3", "영상.mp4", path: "/여행/영상.mp4"),
            item("4", "문서.pdf", path: "/여행/문서.pdf"),
            item("5", "하위.jpg", path: "/여행/하위폴더/하위.jpg"), // 직속 아님
            item("6", "다른곳.jpg", path: "/다른곳.jpg"),
            item("7", "폴더", path: "/여행/폴더", directory: true),
        ]
        let selected = FolderPreviewSelector.select(from: items, folderPath: "/여행")
        XCTAssertEqual(selected.map(\.id), ["2", "1", "3"]) // 이름순(숫자 자연 정렬), 미디어만
        XCTAssertEqual(
            FolderPreviewSelector.select(from: items, folderPath: "/여행", limit: 2).map(\.id),
            ["2", "1"]
        )
        XCTAssertTrue(FolderPreviewSelector.select(from: items, folderPath: "/여행", limit: 0).isEmpty)
        XCTAssertTrue(FolderPreviewSelector.select(from: items, folderPath: "/없음").isEmpty)
    }

    func testSubtitleSidecarMatchesByName() {
        func file(_ name: String, in folder: String = "/영화") -> VaultBrowserItem {
            VaultBrowserItem(id: "\(folder)/\(name)", name: name, isDirectory: false, path: "\(folder)/\(name)")
        }
        let video = file("여행.mp4")
        XCTAssertTrue(file("여행.srt").isSubtitle(for: video))
        XCTAssertTrue(file("여행.KO.SMI").isSubtitle(for: video))
        XCTAssertFalse(file("여행2.srt").isSubtitle(for: video))
        XCTAssertFalse(file("여행.txt").isSubtitle(for: video))
        XCTAssertFalse(file("여행.srt", in: "/다른곳").isSubtitle(for: video))
    }

    func testFolderPreviewLooksIntoSubfoldersAndMusic() async {
        func item(_ name: String, in folder: String, directory: Bool = false) -> VaultBrowserItem {
            VaultBrowserItem(id: "\(folder)/\(name)", name: name, isDirectory: directory, path: "\(folder)/\(name)")
        }
        let tree: [String: [VaultBrowserItem]] = [
            "/모음": [item("가", in: "/모음", directory: true), item("나", in: "/모음", directory: true)],
            "/모음/가": [item("메모.txt", in: "/모음/가"), item("깊이", in: "/모음/가", directory: true)],
            "/모음/나": [item("곡.mp3", in: "/모음/나"), item("곡2.mp3", in: "/모음/나")],
            "/모음/가/깊이": [item("사진.webp", in: "/모음/가/깊이")],
        ]
        // 가까운 폴더가 먼저라, 더 깊은 사진보다 "나"의 첫 곡(앨범 그림)이 표지가 됩니다.
        let cover = await FolderPreviewSelector.selectDeep(folderPath: "/모음") { tree[$0] ?? [] }
        XCTAssertEqual(cover.map(\.name), ["곡.mp3"])
        let deep = await FolderPreviewSelector.selectDeep(folderPath: "/모음/가") { tree[$0] ?? [] }
        XCTAssertEqual(deep.map(\.name), ["사진.webp"])
        let limited = await FolderPreviewSelector.selectDeep(folderPath: "/모음", maximumFolders: 2) { tree[$0] ?? [] }
        XCTAssertTrue(limited.isEmpty)
        XCTAssertTrue(VaultFileKind.animatedImageExtensions.allSatisfy {
            VaultFileKind.classify(name: "a.\($0)", isDirectory: false) == .image
        })
    }

    // MARK: - 동영상 블록 계획

    func testBlockMapping() {
        let fileSize = 10 * mib + 123
        XCTAssertEqual(VideoBlockCachePlanner.blockCount(fileSize: fileSize), 11)
        XCTAssertEqual(VideoBlockCachePlanner.blockCount(fileSize: 0), 0)
        XCTAssertEqual(VideoBlockCachePlanner.blockCount(fileSize: mib), 1)
        XCTAssertEqual(
            VideoBlockCachePlanner.blocks(forByteRange: (mib - 10) ..< (2 * mib + 10), fileSize: fileSize),
            [0, 1, 2]
        )
        XCTAssertEqual(
            VideoBlockCachePlanner.blocks(forByteRange: 0 ..< fileSize, fileSize: fileSize),
            Array(0 ... 10)
        )
        XCTAssertEqual(VideoBlockCachePlanner.blocks(forByteRange: fileSize ..< fileSize, fileSize: fileSize), [])
        XCTAssertEqual(VideoBlockCachePlanner.byteRange(ofBlock: 10, fileSize: fileSize), (10 * mib) ..< fileSize)
        XCTAssertEqual(VideoBlockCachePlanner.byteRange(ofBlock: 0, fileSize: fileSize), 0 ..< mib)
    }

    func testInitialSpanPrefetchBlocks() {
        let fileSize = 20 * mib
        XCTAssertEqual(VideoBlockCachePlanner.initialBlocks(fileSize: fileSize), [0, 1, 19])
        XCTAssertEqual(VideoBlockCachePlanner.initialBlocks(fileSize: 3 * mib), [0, 1, 2])
        XCTAssertEqual(VideoBlockCachePlanner.initialBlocks(fileSize: 2 * mib), [0, 1])
        XCTAssertEqual(VideoBlockCachePlanner.initialBlocks(fileSize: mib), [0])
        XCTAssertEqual(VideoBlockCachePlanner.initialBlocks(fileSize: 0), [])

        XCTAssertEqual(
            VideoBlockCachePlanner.spanBlocks(aroundByteOffset: 10 * mib, fileSize: fileSize),
            [8, 9, 10, 11, 12]
        )
        XCTAssertEqual(VideoBlockCachePlanner.spanBlocks(aroundByteOffset: 0, fileSize: fileSize), [0, 1, 2])
        XCTAssertEqual(
            VideoBlockCachePlanner.spanBlocks(aroundByteOffset: fileSize - 1, fileSize: fileSize),
            [17, 18, 19]
        )

        XCTAssertEqual(VideoBlockCachePlanner.prefetchBlocks(afterByteOffset: 5 * mib, fileSize: fileSize), [6, 7])
        XCTAssertEqual(
            VideoBlockCachePlanner.prefetchBlocks(afterByteOffset: 18 * mib, fileSize: fileSize, count: 5),
            [19]
        )
        XCTAssertEqual(VideoBlockCachePlanner.prefetchBlocks(afterByteOffset: fileSize - 1, fileSize: fileSize), [])
        XCTAssertEqual(VideoBlockCachePlanner.prefetchBlocks(afterByteOffset: fileSize, fileSize: fileSize), [])
    }

    func testVideoBlockLRUProtectsBlocks() {
        var cache = VideoBlockLRUCache(capacityByteCount: 3 * mib)
        func block(_ index: Int, at seconds: TimeInterval, protected: Bool = false) -> VideoBlockCacheEntry {
            VideoBlockCacheEntry(
                fileID: "f", blockIndex: index, byteCount: mib,
                lastAccessAt: at(seconds), isProtected: protected
            )
        }
        XCTAssertTrue(cache.insert(block(0, at: 0, protected: true)).isEmpty)
        XCTAssertTrue(cache.insert(block(5, at: 10)).isEmpty)
        XCTAssertTrue(cache.insert(block(6, at: 20)).isEmpty)
        // 상한 초과: 보호 블록(가장 오래됨)보다 비보호 블록이 먼저 나갑니다.
        var evicted = cache.insert(block(7, at: 30))
        XCTAssertEqual(evicted.map(\.blockIndex), [5])
        XCTAssertTrue(cache.contains(fileID: "f", blockIndex: 0))

        // 접근으로 순서 갱신 후에도 보호 블록은 마지막까지 남습니다.
        XCTAssertTrue(cache.access(fileID: "f", blockIndex: 6, at: at(40)))
        XCTAssertFalse(cache.access(fileID: "f", blockIndex: 99, at: at(40)))
        evicted = cache.insert(block(8, at: 50))
        XCTAssertEqual(evicted.map(\.blockIndex), [7])

        // 비보호 블록이 없으면 오래된 보호 블록부터 나갑니다.
        var protectedOnly = VideoBlockLRUCache(capacityByteCount: 2 * mib)
        protectedOnly.insert(block(0, at: 0, protected: true))
        protectedOnly.insert(block(1, at: 10, protected: true))
        evicted = protectedOnly.insert(block(2, at: 20, protected: true))
        XCTAssertEqual(evicted.map(\.blockIndex), [0])
        XCTAssertEqual(protectedOnly.totalByteCount, 2 * mib)

        cache.remove(fileID: "f")
        XCTAssertEqual(cache.count, 0)
    }

    // MARK: - 스트림 범위·토큰·Range 파서

    func testStreamRangePlanner() throws {
        // 평문 200,000바이트: 헤더 32 + 청크 4개(인증 태그 16×4) = 암호문 200,096바이트.
        let cipherSize: Int64 = 32 + 200_000 + 4 * 16
        // 첫 청크 안 범위: 헤더 뒤 첫 암호 청크 전체가 필요합니다.
        XCTAssertEqual(
            try StreamRangePlanner.cipherByteRange(plainRange: 0 ..< 100, cipherSize: cipherSize),
            32 ..< (32 + 65_552)
        )
        // 청크 경계를 걸치는 범위: 두 청크가 필요합니다.
        XCTAssertEqual(
            try StreamRangePlanner.cipherByteRange(plainRange: 65_530 ..< 65_540, cipherSize: cipherSize),
            32 ..< (32 + 2 * 65_552)
        )
        // 마지막 바이트: 마지막 청크 끝(암호문 끝)까지입니다.
        let tail = try StreamRangePlanner.cipherByteRange(plainRange: 199_999 ..< 200_000, cipherSize: cipherSize)
        XCTAssertEqual(tail.upperBound, cipherSize)
        // 빈 범위는 위치만 돌려줍니다.
        XCTAssertEqual(
            try StreamRangePlanner.cipherByteRange(plainRange: 0 ..< 0, cipherSize: cipherSize),
            32 ..< 32
        )
        XCTAssertThrowsError(
            try StreamRangePlanner.cipherByteRange(plainRange: 0 ..< 200_001, cipherSize: cipherSize)
        )
        XCTAssertThrowsError(
            try StreamRangePlanner.cipherByteRange(plainRange: -1 ..< 10, cipherSize: cipherSize)
        )
    }

    func testLoopbackToken() throws {
        let token = try LoopbackStreamToken.make(randomBytes: Array(0 ..< 32))
        XCTAssertEqual(token.count, 64)
        XCTAssertEqual(token, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
        XCTAssertThrowsError(try LoopbackStreamToken.make(randomBytes: [1, 2, 3])) { error in
            XCTAssertEqual(
                error as? LoopbackTokenError,
                .invalidRandomByteCount(expected: 32, actual: 3)
            )
        }

        XCTAssertTrue(LoopbackStreamToken.isValid(token, expected: token))
        var wrong = token
        wrong.removeLast()
        wrong.append("0")
        XCTAssertFalse(LoopbackStreamToken.isValid(wrong, expected: token))
        XCTAssertFalse(LoopbackStreamToken.isValid("짧음", expected: token))

        let path = LoopbackStreamToken.path(token: token, fileName: "내 영상/최종본.mkv")
        XCTAssertFalse(path.contains(" "))
        let parsed = LoopbackStreamToken.parse(path: path)
        XCTAssertEqual(parsed?.token, token)
        XCTAssertEqual(parsed?.fileName, "내 영상/최종본.mkv")

        XCTAssertNil(LoopbackStreamToken.parse(path: "/stream/짧은토큰/file.mkv"))
        XCTAssertNil(LoopbackStreamToken.parse(path: "/other/\(token)/file.mkv"))
        XCTAssertNil(LoopbackStreamToken.parse(path: "/stream/\(token)/"))
        XCTAssertNil(LoopbackStreamToken.parse(path: "/stream/\(token)/%zz"))
        XCTAssertNil(LoopbackStreamToken.parse(path: "/stream/\(token)/a/b.mkv"))
    }

    func testHTTPRangeParser() {
        XCTAssertEqual(HTTPRangeParser.parse(header: "bytes=0-99", totalSize: 1_000), 0 ..< 100)
        XCTAssertEqual(HTTPRangeParser.parse(header: "bytes=500-", totalSize: 1_000), 500 ..< 1_000)
        XCTAssertEqual(HTTPRangeParser.parse(header: "bytes=-100", totalSize: 1_000), 900 ..< 1_000)
        XCTAssertEqual(HTTPRangeParser.parse(header: "bytes=-5000", totalSize: 1_000), 0 ..< 1_000)
        XCTAssertEqual(HTTPRangeParser.parse(header: "bytes=900-9999", totalSize: 1_000), 900 ..< 1_000) // 끝 클램프
        XCTAssertEqual(HTTPRangeParser.parse(header: "Bytes=0-0", totalSize: 1_000), 0 ..< 1)

        XCTAssertNil(HTTPRangeParser.parse(header: nil, totalSize: 1_000))
        XCTAssertNil(HTTPRangeParser.parse(header: "", totalSize: 1_000))
        XCTAssertNil(HTTPRangeParser.parse(header: "bytes=1000-", totalSize: 1_000)) // 시작이 파일 밖
        XCTAssertNil(HTTPRangeParser.parse(header: "bytes=500-499", totalSize: 1_000))
        XCTAssertNil(HTTPRangeParser.parse(header: "bytes=-0", totalSize: 1_000))
        XCTAssertNil(HTTPRangeParser.parse(header: "bytes=0-99,200-299", totalSize: 1_000)) // 다중 구간 미지원
        XCTAssertNil(HTTPRangeParser.parse(header: "items=0-99", totalSize: 1_000))
        XCTAssertNil(HTTPRangeParser.parse(header: "bytes=abc-def", totalSize: 1_000))
        XCTAssertNil(HTTPRangeParser.parse(header: "bytes=0-99", totalSize: 0))
    }

    // MARK: - 이어보기·재생 설정·갤러리

    func testPlaybackResumeStore() throws {
        var store = PlaybackResumeStore()
        store.save(itemID: "a", position: 120, duration: 600)
        XCTAssertEqual(store.resumePosition(itemID: "a", duration: 600), 120)

        // 5초 미만은 저장하지 않고 기존 기록도 지웁니다.
        store.save(itemID: "a", position: 3, duration: 600)
        XCTAssertNil(store.resumePosition(itemID: "a", duration: 600))

        // 끝 근처(10초 이내)는 다 본 것으로 지웁니다.
        store.save(itemID: "b", position: 595, duration: 600)
        XCTAssertNil(store.resumePosition(itemID: "b", duration: 600))
        store.save(itemID: "b", position: 589, duration: 600)
        XCTAssertEqual(store.resumePosition(itemID: "b", duration: 600), 589)
        // 길이가 짧아진 경우(다른 판본)에는 유효하지 않습니다.
        XCTAssertNil(store.resumePosition(itemID: "b", duration: 595))

        store.clear(itemID: "b")
        XCTAssertNil(store.resumePosition(itemID: "b", duration: 600))

        store.save(itemID: "c", position: 42, duration: 300)
        let restored = try PlaybackResumeStore.decoded(from: store.encoded())
        XCTAssertEqual(restored, store)
    }

    func testPlaybackPreferencesRateSnapping() {
        var preferences = PlaybackPreferences()
        XCTAssertEqual(preferences.rate, 1)
        preferences.setRate(1.4)
        XCTAssertEqual(preferences.rate, 1.5)
        preferences.setRate(0.6)
        XCTAssertEqual(preferences.rate, 0.5)
        preferences.setRate(10)
        XCTAssertEqual(preferences.rate, 2)
        preferences.setRate(.nan)
        XCTAssertEqual(preferences.rate, 2) // 잘못된 값은 무시
        XCTAssertEqual(PlaybackPreferences(rate: 1.13).rate, 1.25)
    }

    func testBackgroundPictureInPictureDefaultsOnAndSurvivesEncoding() throws {
        var preferences = PlaybackPreferences()
        XCTAssertTrue(preferences.backgroundPictureInPicture)
        preferences.backgroundPictureInPicture = false
        let decoded = try JSONDecoder().decode(PlaybackPreferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertFalse(decoded.backgroundPictureInPicture)
        // 이 항목이 없던 예전 저장값은 켠 것으로 읽습니다.
        let legacy = Data(#"{"rate":1,"endBehavior":"stop","scaleMode":"fit","subtitleSize":"normal"}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(PlaybackPreferences.self, from: legacy).backgroundPictureInPicture)
    }

    func testPlaybackStartRetriesTwiceThenReportsAndIgnoresCancellation() {
        var retry = PlaybackStartRetry()
        XCTAssertEqual(retry.recordFailure(domain: "NSURLErrorDomain", code: -1_004), .retry(after: 0.35))
        XCTAssertEqual(retry.recordFailure(domain: "NSURLErrorDomain", code: -1_005), .retry(after: 0.8))
        XCTAssertEqual(retry.recordFailure(domain: "AVFoundationErrorDomain", code: -11_800), .reportFailure)

        var cancelled = PlaybackStartRetry()
        XCTAssertEqual(cancelled.recordFailure(domain: "NSURLErrorDomain", code: -999), .giveUpSilently)
        XCTAssertEqual(cancelled.failedAttempts, 0)
    }

    func testStallDetectorIgnoresSlowOrPausedPlayback() {
        let limit = PlaybackStallDetector.maximumIdleChecks
        var stuck = PlaybackStallDetector()
        XCTAssertFalse(stuck.isStuck(isWaiting: true, loadedEnd: 94))
        let results = (0 ..< limit).map { _ in stuck.isStuck(isWaiting: true, loadedEnd: 94) }
        XCTAssertEqual(results.firstIndex(of: true), limit - 1)

        // 느려도 조금씩 받고 있으면 기다립니다.
        var slow = PlaybackStallDetector()
        XCTAssertFalse((0 ..< limit * 4).contains { slow.isStuck(isWaiting: true, loadedEnd: Double($0 / 30)) })
        var paused = PlaybackStallDetector()
        XCTAssertFalse((0 ..< limit * 4).contains { _ in paused.isStuck(isWaiting: false, loadedEnd: 94) })
    }

    func testGalleryNavigation() {
        var gallery = GalleryNavigationState(itemIDs: ["a", "b", "c"], startingAt: 1)
        XCTAssertEqual(gallery.currentID, "b")
        XCTAssertTrue(gallery.canGoNext)
        XCTAssertTrue(gallery.canGoPrevious)
        XCTAssertTrue(gallery.goNext())
        XCTAssertEqual(gallery.currentID, "c")
        XCTAssertFalse(gallery.goNext())
        XCTAssertEqual(gallery.currentID, "c")
        XCTAssertTrue(gallery.goTo(id: "a"))
        XCTAssertFalse(gallery.canGoPrevious)
        XCTAssertFalse(gallery.goPrevious())
        XCTAssertFalse(gallery.goTo(id: "없음"))
        XCTAssertEqual(gallery.currentID, "a")

        // 시작 인덱스 클램프와 빈 목록
        XCTAssertEqual(GalleryNavigationState(itemIDs: ["a"], startingAt: 99).index, 0)
        XCTAssertEqual(GalleryNavigationState(itemIDs: ["a", "b"], startingAtID: "b").currentID, "b")
        let empty = GalleryNavigationState(itemIDs: [])
        XCTAssertNil(empty.currentID)
        XCTAssertFalse(empty.canGoNext)
        XCTAssertFalse(empty.canGoPrevious)
    }

    // MARK: - 재생 캐시 정책

    func testPlaybackCachePolicyExpiryThenCapacity() {
        let gib: Int64 = 1_024 * 1_024 * 1_024
        let entries = [
            PlaybackCacheEntry(itemID: "만료", byteCount: 4 * gib, lastAccessAt: at(-90_000)), // 1일 초과
            PlaybackCacheEntry(itemID: "오래됨", byteCount: 3 * gib, lastAccessAt: at(-3_600)),
            PlaybackCacheEntry(itemID: "최근", byteCount: 3 * gib, lastAccessAt: at(-60)),
        ]
        // 만료 먼저(4GB 제거) → 남은 6GB가 상한 5GB를 넘어 오래된 것까지 제거합니다.
        let evicted = PlaybackCachePolicy.entriesToEvict(
            entries: entries, capacity: .gigabytes5, expiry: .day, now: base
        )
        XCTAssertEqual(evicted.map(\.itemID), ["만료", "오래됨"])

        // 무제한이면 만료된 것만 나갑니다.
        let unlimited = PlaybackCachePolicy.entriesToEvict(
            entries: entries, capacity: .unlimited, expiry: .day, now: base
        )
        XCTAssertEqual(unlimited.map(\.itemID), ["만료"])

        // 상한 안이고 만료도 없으면 아무것도 나가지 않습니다.
        let none = PlaybackCachePolicy.entriesToEvict(
            entries: entries, capacity: .gigabytes50, expiry: .week, now: base
        )
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(PlaybackCacheCapacity.unlimited.koreanTitle, "무제한")
        XCTAssertNil(PlaybackCacheCapacity.unlimited.byteCount)
        XCTAssertEqual(PlaybackCacheExpiry.week.timeInterval, 604_800)
        XCTAssertEqual(PlaybackCacheExpiry.hour.koreanTitle, "1시간")
    }
}

// swiftlint:enable type_body_length
