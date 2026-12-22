import CryptoKit
import DriveClient
import Foundation
import VaultCore

/// 썸네일 JPEG를 메모리와 기기 Caches 폴더에 보관합니다.
///
/// 같은 사진의 썸네일을 볼 때마다 원본을 다시 내려받지 않게 하고, 동시에
/// 만드는 썸네일 수를 제한해 목록을 넘길 때 Drive 요청이 몰리지 않게 합니다.
///
/// - Drive에는 아무것도 쓰지 않습니다(Drive 무오염 원칙). 캐시는 기기에만 있습니다.
/// - 파일 이름은 항목 식별자·크기·수정 시각·픽셀 크기의 SHA-256 해시라,
///   캐시 폴더에 Drive 식별자나 파일 이름이 남지 않습니다.
/// - Caches 폴더라 기기 저장 공간이 부족하면 iOS가 지울 수 있고, 로그아웃할 때
///   앱이 모두 지웁니다.
actor AppThumbnailCache {
    static let shared = AppThumbnailCache()

    /// 이보다 큰 원본은 메모리를 많이 쓰므로 동영상과 같은 줄에서 만듭니다.
    static let lightSourceByteLimit: Int64 = 8 * 1_024 * 1_024
    /// 작은 사진을 동시에 만드는 수의 상한입니다. 사진마다 Drive 첫 응답에 1초 넘게 걸려 여러 장을 함께 받습니다.
    private static let maximumLightBuilds = 12
    /// 동영상과 큰 사진을 동시에 만드는 수의 상한입니다.
    private static let maximumHeavyBuilds = 3
    /// 뷰어에서 연 사진·동영상을 동시에 만드는 수의 상한입니다.
    private static let maximumViewerBuilds = 4
    /// 오래 이어질 때의 초당 시작 수입니다. 초당 16장을 넘기면 Google이 1분쯤 계정의 모든 요청을
    /// 거절하므로(PC판 실측), PC 앱과 함께 써도 넘지 않게 잡습니다.
    private static let buildsPerSecond = 8.0
    /// 쉬고 난 뒤 기다리지 않고 바로 시작할 수 있는 수입니다.
    private static let buildBurst = 40.0
    /// 기기 저장 공간에 두는 썸네일의 상한입니다(기획 기본값 2GB).
    private static let deviceByteLimit: Int64 = 2 * 1_024 * 1_024 * 1_024
    /// 메모리 캐시 총량 상한(바이트)입니다.
    private static let memoryByteLimit = 48 * 1_024 * 1_024
    /// 만들다 실패한 썸네일을 다시 시도하지 않는 시간(초)입니다.
    private static let failureRetryInterval: TimeInterval = 300

    private let memory: NSCache<NSString, NSData>
    private let directory: URL
    private let lightLane = BuildLane(limit: AppThumbnailCache.maximumLightBuilds)
    private let heavyLane = BuildLane(limit: AppThumbnailCache.maximumHeavyBuilds)
    private let viewerLane = BuildLane(limit: AppThumbnailCache.maximumViewerBuilds)
    private var hasTrimmed = false
    /// 다음 썸네일을 시작해도 되는 시각입니다.
    private var nextBuildTime: TimeInterval = 0
    /// 최근에 실패한 키와 그 시각입니다. 목록을 넘길 때마다 같은 원본을 다시
    /// 내려받다 또 실패하는 일을 막습니다.
    private var failedAt: [String: Date] = [:]
    /// 만들고 있는 썸네일입니다. 같은 키를 여러 화면이 동시에 요청하면 원본을
    /// 한 번만 내려받고 결과를 나눠 씁니다(이슈 #12).
    private var inFlight: [String: InFlightBuild] = [:]

    /// 느린 것이 빠른 것을 막지 않도록 나눈 줄입니다.
    enum Lane {
        case light
        case heavy
        case viewer
    }

    /// 줄 하나의 상태입니다. 이 actor 안에서만 씁니다.
    private final class BuildLane {
        let limit: Int
        var running = 0
        var waiters: [CheckedContinuation<Void, Never>] = []

        init(limit: Int) {
            self.limit = limit
        }
    }

    private struct InFlightBuild {
        let id: UUID
        let task: Task<Data?, Error>
        var waiterCount: Int
    }

    init(directory: URL? = nil) {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = Self.memoryByteLimit
        memory = cache
        self.directory = directory ?? Self.defaultDirectory()
    }

    static func key(for item: VaultBrowserItem, pixelSize: Int) -> String {
        key(itemID: item.id, size: item.size, modifiedAt: item.modifiedAt, pixelSize: pixelSize)
    }

    /// 이미 만들어 둔 것 중 가장 선명한 썸네일입니다. 없으면 만들지 않고 `nil`을 돌려줍니다.
    func sharpestCachedThumbnail(for item: VaultBrowserItem) -> Data? {
        for size in ThumbnailRenditionSize.allCases.reversed() {
            if let data = cachedData(forKey: Self.key(for: item, pixelSize: size.pixelSize)) {
                return data
            }
        }
        return nil
    }

    /// 캐시 키입니다. 항목이 바뀌면(크기·수정 시각) 다른 키가 됩니다.
    static func key(
        itemID: String,
        size: Int64,
        modifiedAt: Date?,
        pixelSize: Int
    ) -> String {
        let modified = modifiedAt.map { String(Int64($0.timeIntervalSince1970)) } ?? "-"
        let source = "\(itemID)|\(size)|\(modified)|\(pixelSize)"
        let digest = SHA256.hash(data: Data(source.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 캐시에 있으면 그대로 돌려주고, 없으면 `make`로 만들어 저장합니다.
    ///
    /// 같은 키를 이미 만들고 있으면 그 결과를 함께 기다립니다. 기다리던 화면이
    /// 모두 사라지면 만들던 작업도 멈춥니다.
    ///
    /// 만드는 작업은 줄마다 정해진 수까지만 돕니다. 차례를
    /// 기다리는 동안 요청이 취소되면(화면에서 사라진 행) 만들지 않고 끝냅니다.
    /// 최근에 실패한 키는 `failureRetryInterval` 동안 만들지 않고 `nil`을 돌려줍니다.
    func thumbnail(
        forKey key: String,
        lane: Lane = .light,
        make: @escaping @Sendable () async throws -> Data?
    ) async throws -> Data? {
        if let cached = cachedData(forKey: key) {
            return cached
        }
        if let failed = failedAt[key], Date().timeIntervalSince(failed) < Self.failureRetryInterval {
            return nil
        }
        let build: InFlightBuild
        if var current = inFlight[key] {
            current.waiterCount += 1
            inFlight[key] = current
            build = current
        } else {
            let id = UUID()
            let task = Task {
                defer { removeBuild(forKey: key, id: id) }
                return try await buildThumbnail(
                    forKey: key,
                    lane: buildLane(for: lane),
                    make: make
                )
            }
            build = InFlightBuild(id: id, task: task, waiterCount: 1)
            inFlight[key] = build
        }
        return try await withTaskCancellationHandler {
            try await build.task.value
        } onCancel: {
            Task { await self.cancelWaiting(forKey: key, id: build.id) }
        }
    }

    private func buildLane(for lane: Lane) -> BuildLane {
        switch lane {
        case .light: lightLane
        case .heavy: heavyLane
        case .viewer: viewerLane
        }
    }

    private func removeBuild(forKey key: String, id: UUID) {
        if inFlight[key]?.id == id {
            inFlight[key] = nil
        }
    }

    private func cancelWaiting(forKey key: String, id: UUID) {
        guard var build = inFlight[key], build.id == id else {
            return
        }
        build.waiterCount -= 1
        if build.waiterCount > 0 {
            inFlight[key] = build
        } else {
            build.task.cancel()
            inFlight[key] = nil
        }
    }

    private func buildThumbnail(
        forKey key: String,
        lane: BuildLane,
        make: @Sendable () async throws -> Data?
    ) async throws -> Data? {
        await acquireBuildSlot(in: lane)
        defer { releaseBuildSlot(in: lane) }
        try Task.checkCancellation()
        try await waitForBuildRate()
        do {
            let data = try await make()
            if let data, !data.isEmpty {
                store(data, forKey: key)
                failedAt[key] = nil
            }
            return data
        } catch {
            // 화면에서 사라져 취소됐거나 연결이 끊긴 것은 파일 탓이 아니므로 실패로 치지 않습니다.
            if !Task.isCancelled, !Self.isConnectionProblem(error) {
                failedAt[key] = Date()
            }
            throw error
        }
    }

    /// 연결이 돌아오면 바로 다시 만들 수 있는 오류인지 여부입니다.
    private static func isConnectionProblem(_ error: Error) -> Bool {
        switch error as? DriveError {
        case .networkUnavailable?, .connectionInterrupted?, .transportFailed?:
            true
        default:
            false
        }
    }

    /// 메모리가 모자랄 때 비웁니다. 기기에 저장한 것은 그대로라 다시 받지 않습니다.
    func releaseMemory() {
        memory.removeAllObjects()
    }

    /// 메모리와 디스크의 썸네일을 모두 지웁니다(로그아웃 시).
    func removeAll() {
        // 만들던 것이 지운 뒤에 다시 저장되지 않게 멈춥니다.
        inFlight.values.forEach { $0.task.cancel() }
        inFlight.removeAll()
        memory.removeAllObjects()
        failedAt.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    /// 기기에 저장한 썸네일 수와 크기입니다(진단 리포트용).
    nonisolated func diskUsage() async -> (count: Int, bytes: Int64) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        let bytes = files.reduce(Int64(0)) { total, file in
            total + Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return (files.count, bytes)
    }

    // MARK: - 저장소

    func cachedData(forKey key: String) -> Data? {
        if let cached = memory.object(forKey: key as NSString) {
            return cached as Data
        }
        guard let data = try? Data(contentsOf: fileURL(forKey: key)), !data.isEmpty else {
            return nil
        }
        memory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        return data
    }

    func store(_ data: Data, forKey key: String) {
        trimOncePerLaunch()
        memory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        // 디스크에 못 써도 메모리 캐시로 동작하므로 실패는 넘어갑니다.
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try? data.write(
            to: fileURL(forKey: key),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    private func trimOncePerLaunch() {
        guard !hasTrimmed else { return }
        hasTrimmed = true
        let directory = directory
        Task.detached(priority: .background) {
            Self.trim(directory: directory, toByteCount: Self.deviceByteLimit)
        }
    }

    private func fileURL(forKey key: String) -> URL {
        directory.appendingPathComponent("\(key).jpg", isDirectory: false)
    }

    private static func defaultDirectory() -> URL {
        let caches = FileManager.default.urls(
            for: .cachesDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("CloudVaultThumbnails", isDirectory: true)
    }

    // MARK: - 동시 실행 제한

    private func acquireBuildSlot(in lane: BuildLane) async {
        if lane.running < lane.limit {
            lane.running += 1
            return
        }
        await withCheckedContinuation { continuation in
            lane.waiters.append(continuation)
        }
    }

    private func releaseBuildSlot(in lane: BuildLane) {
        if lane.waiters.isEmpty {
            lane.running -= 1
        } else {
            // 자리를 그대로 다음 대기자에게 넘깁니다.
            lane.waiters.removeFirst().resume()
        }
    }

    private func waitForBuildRate() async throws {
        let now = Date().timeIntervalSinceReferenceDate
        let start = max(nextBuildTime, now - Self.buildBurst / Self.buildsPerSecond)
        nextBuildTime = start + 1 / Self.buildsPerSecond
        if start > now {
            try await Task.sleep(for: .seconds(start - now))
        }
    }
}

extension AppThumbnailCache {
    private struct StoredFile {
        let url: URL
        let size: Int64
        let date: Date
    }

    /// 상한을 넘으면 먼저 만든 것부터 상한의 90%까지 지웁니다.
    static func trim(directory: URL, toByteCount limit: Int64) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys)
        )) ?? []).compactMap { url in
            (try? url.resourceValues(forKeys: keys)).map { values in
                StoredFile(
                    url: url,
                    size: Int64(values.fileSize ?? 0),
                    date: values.contentModificationDate ?? .distantPast
                )
            }
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        for file in files.sorted(by: { $0.date < $1.date }) where total > limit / 10 * 9 {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }
}
