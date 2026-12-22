// swiftlint:disable type_body_length
import Foundation
import VaultCore

/// `MediaDataProvider` 앞에 붙는 1MB 블록 캐시입니다(PRD 5.5).
///
/// - 1차 계층은 메모리 LRU 캐시(최대 64MB)이고, `diskCache`를 넘기면
///   `PlaybackCacheStore`가 2차 계층으로 붙어 블록을 `itemID#blockIndex`
///   키로 디스크에 보관합니다. 앱을 다시 켜도 한 번 본 구간은 Drive에
///   다시 요청하지 않습니다.
/// - 블록 배치·축출 규칙은 VaultCore의 `VideoBlockCachePlanner`와
///   `VideoBlockLRUCache`를 그대로 재사용합니다(1MB 블록, 최대 64MB).
/// - 처음 열 때는 HEAD 2블록 + TAIL 1블록을 보호 블록으로 먼저 확보하고
///   (`prepareForThumbnail`), 읽는 동안에는 읽기 위치 주변 SPAN 2블록과
///   HEAD/TAIL을 보호해 축출을 마지막까지 미룹니다.
/// - 파일 크기를 안 첫 읽기(`readPlainRange`)에서도 HEAD/TAIL 블록을
///   동시에 미리 받기 시작해, `bytes=0-1` 탐침 뒤에 `moov`가 파일 끝에
///   있는 동영상의 목차를 왕복 대기 없이 읽습니다.
/// - 루프백 프록시(`LoopbackStreamServer`)와 리소스 로더 델리게이트는
///   이 프로바이더를 감싸면 Range 요청이 블록 단위로 재사용됩니다.
///
/// 동시 요청이 같은 블록을 동시에 가져올 수 있습니다(actor 재진입).
/// 중복 fetch는 낭비일 뿐 결과는 같으며, 나중에 도착한 블록이 캐시를
/// 덮어써도 내용은 동일합니다. 항목 ID는 메모리 안 키로만 쓰고
/// 로그·오류 메시지에 노출하지 않습니다.
public actor BlockCachingMediaDataProvider: MediaDataProvider {
    private let base: any MediaDataProvider
    /// 메모리 캐시 아래의 디스크 캐시입니다. nil이면 메모리 캐시만 씁니다.
    private let diskCache: PlaybackCacheStore?
    private var cache: VideoBlockLRUCache
    private var blockData: [String: Data] = [:]
    private var plainSizes: [String: Int64] = [:]
    /// 미리 받는 중인 블록입니다. 같은 블록을 읽으려는 요청은 이 작업을 함께 기다립니다.
    private var prefetches: [String: Task<Data, Error>] = [:]
    /// 첫·끝 블록 선조회를 이미 시작한 항목입니다.
    private var initialPrefetchesStarted: Set<String> = []
    /// 캐시 비우기 세대입니다. 비우기 전에 시작한 블록 요청이 비운 뒤에
    /// 디스크·메모리 캐시를 다시 채우지 않도록 저장 직전에 비교합니다.
    private var cacheGeneration = 0

    /// - Parameter capacityByteCount: 메모리 블록 캐시 전체 상한입니다.
    ///   기본값은 기획 상한인 64MB입니다.
    /// - Parameter diskCache: 메모리 캐시가 비었거나 앱을 다시 켰을 때 읽을
    ///   디스크 캐시입니다. 디스크 오류는 재생을 막지 않고 메모리·Drive 경로로 이어갑니다.
    public init(
        base: any MediaDataProvider,
        capacityByteCount: Int64 = VideoBlockCachePlanner.maxCacheByteCount,
        diskCache: PlaybackCacheStore? = nil
    ) {
        self.base = base
        self.diskCache = diskCache
        cache = VideoBlockLRUCache(capacityByteCount: capacityByteCount)
    }

    // MARK: - MediaDataProvider

    public func plainSize(itemID: String) async throws -> Int64 {
        if let cached = plainSizes[itemID] {
            return cached
        }
        let size = try await base.plainSize(itemID: itemID)
        guard size >= 0 else {
            throw MediaStreamError.invalidPlainSize
        }
        plainSizes[itemID] = size
        return size
    }

    public func readPlainRange(itemID: String, range: Range<Int64>) async throws -> Data {
        let fileSize = try await plainSize(itemID: itemID)
        let lower = max(0, range.lowerBound)
        let upper = min(fileSize, range.upperBound)
        guard lower < upper else { return Data() }
        let clampedRange = lower ..< upper

        // 파일 크기를 안 첫 읽기에서 첫 블록과 끝 블록을 동시에 미리 받습니다.
        // 작은 탐침(bytes=0-1) 뒤 바로 파일 끝 목차(moov)를 읽어도 왕복을 더 기다리지 않습니다.
        startInitialPrefetchIfNeeded(itemID: itemID, fileSize: fileSize)

        let protected = protectedBlocks(itemID: itemID, fileSize: fileSize, around: lower)
        refreshProtection(itemID: itemID, protected: protected)

        // 축출이 일어나도 이번 응답 조립에 쓸 블록은 로컬에 붙잡아 둡니다.
        // 요청 범위에 걸친 블록은 동시에 읽습니다. 블록을 하나씩 기다리면 여러 블록에
        // 걸친 구간(시크 직후, 대표 장면 추출 등)이 블록 수만큼 느려집니다.
        let blockIndexes = VideoBlockCachePlanner.blocks(
            forByteRange: clampedRange, fileSize: fileSize
        )
        let protection = protected
        var resolved: [Int: Data] = [:]
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            for blockIndex in blockIndexes {
                group.addTask {
                    let data = try await self.block(
                        itemID: itemID,
                        blockIndex: blockIndex,
                        fileSize: fileSize,
                        isProtected: protection.contains(blockIndex)
                    )
                    return (blockIndex, data)
                }
            }
            for try await (blockIndex, data) in group {
                resolved[blockIndex] = data
            }
        }

        var result = Data()
        result.reserveCapacity(Int(clampedRange.count))
        for blockIndex in resolved.keys.sorted() {
            guard let data = resolved[blockIndex] else { continue }
            let blockRange = VideoBlockCachePlanner.byteRange(
                ofBlock: blockIndex, fileSize: fileSize
            )
            let sliceLower = max(clampedRange.lowerBound, blockRange.lowerBound)
            let sliceUpper = min(clampedRange.upperBound, blockRange.upperBound)
            guard sliceLower < sliceUpper else { continue }
            let start = Int(sliceLower - blockRange.lowerBound)
            let end = min(Int(sliceUpper - blockRange.lowerBound), data.count)
            guard start < end else {
                throw MediaStreamError.incompleteBlock
            }
            result.append(data.subdata(in: start ..< end))
        }
        guard Int64(result.count) == clampedRange.count else {
            throw MediaStreamError.incompleteBlock
        }
        return result
    }

    // MARK: - 미리 받기

    /// `range`와 그 뒤 `byteCount`만큼의 블록을 기다리지 않고 동시에 받기 시작합니다.
    /// 실패한 블록은 그 블록을 읽는 요청에서 오류가 나거나 다시 받습니다.
    ///
    /// 바로 앞 블록을 이미 읽었거나, 요청한 범위가 블록 하나(1MB) 이상이면 받습니다.
    /// 스트리밍 응답이 1MB씩 읽을 때는 시크 직후처럼 앞 블록이 없어도 바로 미리 받아
    /// 다음 블록을 기다리지 않게 합니다. 작은 탐침 요청(`bytes=0-1`)과 목차만 읽는
    /// 요청은 건너뛰어, 처음 열 때 파일 끝의 목차(moov)가 회선을 나눠 쓰지 않게 합니다.
    func prefetch(itemID: String, range: Range<Int64>, thenAhead byteCount: Int64) async throws {
        let fileSize = try await plainSize(itemID: itemID)
        let lower = max(0, range.lowerBound)
        let requestedUpper = min(fileSize, max(0, range.upperBound))
        let upper = min(fileSize, range.upperBound + byteCount)
        let previousBlock = Int(lower / VideoBlockCachePlanner.blockByteCount) - 1
        let isStreamingRead = requestedUpper - lower >= VideoBlockCachePlanner.blockByteCount
        guard lower < upper, isStreamingRead || blockData["\(itemID)#\(previousBlock)"] != nil else { return }
        startFetching(
            VideoBlockCachePlanner.blocks(forByteRange: lower ..< upper, fileSize: fileSize),
            itemID: itemID,
            fileSize: fileSize
        )
    }

    /// 재생을 시작할 때 꼭 필요한 파일 앞과 끝(목차) 블록을 기다리지 않고 동시에 받기 시작합니다.
    /// 차례로 받으면 Drive 첫 응답(1~1.5초)을 여러 번 기다립니다.
    public func prewarm(itemID: String) async throws {
        let fileSize = try await plainSize(itemID: itemID)
        initialPrefetchesStarted.insert(itemID)
        startFetching(
            VideoBlockCachePlanner.initialBlocks(fileSize: fileSize),
            itemID: itemID,
            fileSize: fileSize
        )
    }

    /// 첫 읽기에서 HEAD/TAIL 블록 선조회를 한 번만 시작합니다.
    private func startInitialPrefetchIfNeeded(itemID: String, fileSize: Int64) {
        guard !initialPrefetchesStarted.contains(itemID) else { return }
        initialPrefetchesStarted.insert(itemID)
        startFetching(
            VideoBlockCachePlanner.initialBlocks(fileSize: fileSize),
            itemID: itemID,
            fileSize: fileSize
        )
    }

    private func startFetching(_ blocks: some Sequence<Int>, itemID: String, fileSize: Int64) {
        for blockIndex in blocks {
            let key = "\(itemID)#\(blockIndex)"
            guard blockData[key] == nil, prefetches[key] == nil else { continue }
            prefetches[key] = Task {
                defer { prefetches[key] = nil }
                return try await fetchBlock(
                    itemID: itemID,
                    blockIndex: blockIndex,
                    fileSize: fileSize,
                    isProtected: false
                )
            }
        }
    }

    // MARK: - 썸네일 준비와 캐시 관리

    /// 동영상 썸네일·재생 시작 전에 HEAD 2블록 + TAIL 1블록을 보호
    /// 블록으로 먼저 받아 둡니다. 평문 전체 크기를 반환합니다.
    ///
    /// 세 블록은 동시에 받습니다. 차례로 받으면 Drive 첫 응답을 세 번 기다려,
    /// 목차(moov)가 파일 끝에 있는 동영상의 대표 장면이 그만큼 늦어집니다.
    @discardableResult
    public func prepareForThumbnail(itemID: String) async throws -> Int64 {
        let fileSize = try await plainSize(itemID: itemID)
        let initial = VideoBlockCachePlanner.initialBlocks(fileSize: fileSize)
        let protected = Set(initial)
        refreshProtection(itemID: itemID, protected: protected)
        initialPrefetchesStarted.insert(itemID)
        startFetching(initial, itemID: itemID, fileSize: fileSize)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for blockIndex in initial {
                group.addTask {
                    _ = try await self.block(
                        itemID: itemID,
                        blockIndex: blockIndex,
                        fileSize: fileSize,
                        isProtected: true
                    )
                }
            }
            try await group.waitForAll()
        }
        // 선조회 작업이 넣은 블록을 보호 블록으로 올립니다.
        refreshProtection(itemID: itemID, protected: protected)
        return fileSize
    }

    /// 현재 캐시에 들어 있는 블록 바이트 합계입니다(최대 64MB).
    public var cachedByteCount: Int64 {
        cache.totalByteCount
    }

    /// 현재 캐시에 들어 있는 블록 수입니다.
    public var cachedBlockCount: Int {
        cache.count
    }

    /// 특정 블록이 캐시에 있는지 확인합니다.
    public func isBlockCached(itemID: String, blockIndex: Int) -> Bool {
        cache.contains(fileID: itemID, blockIndex: blockIndex)
    }

    /// 한 항목의 블록과 크기 캐시를 지웁니다. 디스크 캐시의 블록도 함께 지웁니다.
    public func removeCachedBlocks(itemID: String) async {
        cache.remove(fileID: itemID)
        blockData = blockData.filter { !isKey($0.key, forItemID: itemID) }
        let pendingKeys = prefetches.keys.filter { isKey($0, forItemID: itemID) }
        for key in pendingKeys {
            prefetches[key]?.cancel()
            prefetches[key] = nil
        }
        let fileSize = plainSizes[itemID]
        plainSizes[itemID] = nil
        initialPrefetchesStarted.remove(itemID)
        if let fileSize, let diskCache {
            let blockCount = VideoBlockCachePlanner.blockCount(fileSize: fileSize)
            _ = await diskCache.removeBlocks(itemID: itemID, blockCount: blockCount)
        }
    }

    /// 모든 블록과 크기 캐시를 지웁니다. 디스크 캐시도 함께 비웁니다.
    public func removeAllCachedBlocks() async {
        cacheGeneration &+= 1
        prefetches.values.forEach { $0.cancel() }
        prefetches.removeAll()
        cache.removeAll()
        blockData.removeAll()
        plainSizes.removeAll()
        initialPrefetchesStarted.removeAll()
        if let diskCache {
            _ = try? await diskCache.clear()
        }
    }

    // MARK: - 내부 구현

    /// HEAD/TAIL + 읽기 위치 주변 SPAN 블록 집합입니다.
    private func protectedBlocks(
        itemID _: String,
        fileSize: Int64,
        around offset: Int64
    ) -> Set<Int> {
        var protected = Set(VideoBlockCachePlanner.initialBlocks(fileSize: fileSize))
        protected.formUnion(
            VideoBlockCachePlanner.spanBlocks(aroundByteOffset: offset, fileSize: fileSize)
        )
        return protected
    }

    /// 이미 캐시된 이 항목 블록들의 보호 여부를 현재 보호 집합에 맞춥니다.
    /// 재생 위치가 옮겨 가면 옛 SPAN 블록이 비보호로 강등돼 먼저 축출됩니다.
    private func refreshProtection(itemID: String, protected: Set<Int>) {
        for entry in cache.entries.values where entry.fileID == itemID {
            let shouldProtect = protected.contains(entry.blockIndex)
            guard entry.isProtected != shouldProtect else { continue }
            var updated = entry
            updated.isProtected = shouldProtect
            applyEvictions(cache.insert(updated))
        }
    }

    private func block(
        itemID: String,
        blockIndex: Int,
        fileSize: Int64,
        isProtected: Bool
    ) async throws -> Data {
        let key = "\(itemID)#\(blockIndex)"
        if let cached = blockData[key] {
            // 접근 시각과 보호 여부를 갱신합니다.
            let entry = VideoBlockCacheEntry(
                fileID: itemID,
                blockIndex: blockIndex,
                byteCount: Int64(cached.count),
                lastAccessAt: Date(),
                isProtected: isProtected
            )
            applyEvictions(cache.insert(entry))
            return cached
        }
        if let prefetch = prefetches[key] {
            do {
                return try await prefetch.value
            } catch {
                // 캐시 비우기는 미리 받기만 멈춥니다. 재생 중인 이 요청은 직접 받아 이어 갑니다.
                guard prefetch.isCancelled, !Task.isCancelled else { throw error }
            }
        }
        return try await fetchBlock(
            itemID: itemID,
            blockIndex: blockIndex,
            fileSize: fileSize,
            isProtected: isProtected
        )
    }

    private func fetchBlock(
        itemID: String,
        blockIndex: Int,
        fileSize: Int64,
        isProtected: Bool
    ) async throws -> Data {
        let key = "\(itemID)#\(blockIndex)"
        let generation = cacheGeneration
        let blockRange = VideoBlockCachePlanner.byteRange(
            ofBlock: blockIndex, fileSize: fileSize
        )
        guard !blockRange.isEmpty else {
            throw MediaStreamError.incompleteBlock
        }
        // 디스크 캐시(2차 계층)에 있으면 Drive에 다시 요청하지 않습니다.
        // 선조회 작업도 같은 경로를 타므로 메모리 캐시가 빈 새 실행에서도 바로 읽힙니다.
        if let diskCache, let cached = await diskCache.cachedBlock(
            itemID: itemID, blockIndex: blockIndex
        ) {
            if Int64(cached.count) == blockRange.count {
                if let raced = blockData[key] {
                    return raced
                }
                // 기다리는 사이 캐시가 비워졌으면 메모리에 다시 넣지 않고 이번 응답으로만 씁니다.
                guard generation == cacheGeneration else {
                    return cached
                }
                return insertMemoryBlock(
                    cached,
                    itemID: itemID,
                    blockIndex: blockIndex,
                    isProtected: isProtected
                )
            }
            // 크기가 맞지 않는 옛 캐시 블록은 버리고 원본에서 다시 받습니다.
            _ = await diskCache.removeBlock(itemID: itemID, blockIndex: blockIndex)
        }
        let fetched = try await base.readPlainRange(itemID: itemID, range: blockRange)
        guard Int64(fetched.count) == blockRange.count else {
            throw MediaStreamError.incompleteBlock
        }
        // 슬라이스일 수 있는 Data를 0 기준 인덱스로 정규화합니다.
        let normalized = fetched.startIndex == 0 ? fetched : Data(fetched)

        // 기다리는 사이 다른 요청이 같은 블록을 넣었을 수 있습니다.
        if let raced = blockData[key] {
            return raced
        }
        return await cacheFetchedBlock(
            normalized,
            itemID: itemID,
            blockIndex: blockIndex,
            isProtected: isProtected,
            generation: generation
        )
    }

    /// 받은 블록을 디스크·메모리 캐시에 넣습니다.
    ///
    /// 비우기 전에 시작한 요청이 비운 뒤에 캐시를 다시 채우지 않도록, 받는 사이
    /// 비우기 세대가 바뀌었거나 요청이 취소됐으면 이번 응답으로만 돌려줍니다.
    /// 디스크 저장 실패는 재생을 막지 않습니다.
    private func cacheFetchedBlock(
        _ normalized: Data,
        itemID: String,
        blockIndex: Int,
        isProtected: Bool,
        generation: Int
    ) async -> Data {
        guard generation == cacheGeneration, !Task.isCancelled else {
            return normalized
        }
        if let diskCache {
            try? await diskCache.storeBlock(
                data: normalized, itemID: itemID, blockIndex: blockIndex
            )
            if generation != cacheGeneration || Task.isCancelled {
                _ = await diskCache.removeBlock(itemID: itemID, blockIndex: blockIndex)
                return normalized
            }
        }
        return insertMemoryBlock(
            normalized,
            itemID: itemID,
            blockIndex: blockIndex,
            isProtected: isProtected
        )
    }

    /// 블록을 메모리 캐시와 LRU 목록에 넣습니다.
    private func insertMemoryBlock(
        _ data: Data,
        itemID: String,
        blockIndex: Int,
        isProtected: Bool
    ) -> Data {
        let key = "\(itemID)#\(blockIndex)"
        blockData[key] = data
        let entry = VideoBlockCacheEntry(
            fileID: itemID,
            blockIndex: blockIndex,
            byteCount: Int64(data.count),
            lastAccessAt: Date(),
            isProtected: isProtected
        )
        applyEvictions(cache.insert(entry))
        return data
    }

    private func applyEvictions(_ evicted: [VideoBlockCacheEntry]) {
        for entry in evicted {
            blockData[entry.key] = nil
        }
    }

    private func isKey(_ key: String, forItemID itemID: String) -> Bool {
        key.hasPrefix("\(itemID)#")
    }
}

// swiftlint:enable type_body_length
