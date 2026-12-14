import CryptoKit
import Foundation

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

    /// 동시에 만드는 썸네일 수의 상한입니다.
    private static let maximumConcurrentBuilds = 3
    /// 메모리 캐시 총량 상한(바이트)입니다.
    private static let memoryByteLimit = 48 * 1_024 * 1_024
    /// 만들다 실패한 썸네일을 다시 시도하지 않는 시간(초)입니다.
    private static let failureRetryInterval: TimeInterval = 300

    private let memory: NSCache<NSString, NSData>
    private let directory: URL
    private var runningBuilds = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// 최근에 실패한 키와 그 시각입니다. 목록을 넘길 때마다 같은 원본을 다시
    /// 내려받다 또 실패하는 일을 막습니다.
    private var failedAt: [String: Date] = [:]

    init(directory: URL? = nil) {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = Self.memoryByteLimit
        memory = cache
        self.directory = directory ?? Self.defaultDirectory()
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
    /// 만드는 작업은 한 번에 `maximumConcurrentBuilds`개까지만 돕니다. 차례를
    /// 기다리는 동안 요청이 취소되면(화면에서 사라진 행) 만들지 않고 끝냅니다.
    /// 최근에 실패한 키는 `failureRetryInterval` 동안 만들지 않고 `nil`을 돌려줍니다.
    func thumbnail(
        forKey key: String,
        make: @Sendable () async throws -> Data?
    ) async throws -> Data? {
        if let cached = cachedData(forKey: key) {
            return cached
        }
        if let failed = failedAt[key], Date().timeIntervalSince(failed) < Self.failureRetryInterval {
            return nil
        }
        await acquireBuildSlot()
        defer { releaseBuildSlot() }
        try Task.checkCancellation()
        // 차례를 기다리는 사이 다른 요청이 같은 썸네일을 만들었을 수 있습니다.
        if let cached = cachedData(forKey: key) {
            return cached
        }
        do {
            let data = try await make()
            if let data, !data.isEmpty {
                store(data, forKey: key)
                failedAt[key] = nil
            }
            return data
        } catch {
            // 화면에서 사라져 취소된 요청은 실패로 치지 않습니다.
            if !Task.isCancelled {
                failedAt[key] = Date()
            }
            throw error
        }
    }

    /// 메모리와 디스크의 썸네일을 모두 지웁니다(로그아웃 시).
    func removeAll() {
        memory.removeAllObjects()
        failedAt.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - 저장소

    private func cachedData(forKey key: String) -> Data? {
        if let cached = memory.object(forKey: key as NSString) {
            return cached as Data
        }
        guard let data = try? Data(contentsOf: fileURL(forKey: key)), !data.isEmpty else {
            return nil
        }
        memory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        return data
    }

    private func store(_ data: Data, forKey key: String) {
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

    private func acquireBuildSlot() async {
        if runningBuilds < Self.maximumConcurrentBuilds {
            runningBuilds += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseBuildSlot() {
        if waiters.isEmpty {
            runningBuilds -= 1
        } else {
            // 자리를 그대로 다음 대기자에게 넘깁니다.
            waiters.removeFirst().resume()
        }
    }
}
