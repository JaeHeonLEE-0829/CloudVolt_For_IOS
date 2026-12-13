import Foundation
import VaultCore
import VaultCrypto

/// 재생 캐시의 파일 시스템 실저장소입니다(PRD 5.10).
///
/// - 기본 위치는 App Group 컨테이너의 `Caches/playback`입니다. 메타데이터는
///   기기 로컬에만 두고 Google Drive에는 올리지 않습니다.
/// - 항목 파일 이름은 `entry-<항목 ID의 SHA-256>.<확장자>`입니다. 항목 ID
///   (Drive fileId)를 파일 이름·로그·오류 메시지에 노출하지 않습니다.
/// - 마지막 접근 시각은 파일 수정 시각으로 관리합니다. 조회 시 touch해
///   만료·LRU 축출 기준을 갱신합니다.
/// - 축출 순서는 VaultCore `PlaybackCachePolicy`와 같습니다. 만료된 항목을
///   먼저, 그다음 용량 초과분을 오래된 순으로 지웁니다.
/// - 설정은 캐시 폴더의 `settings.json`에 저장되며, 캐시를 비워도
///   설정은 남습니다. 사용량 계산은 설정 파일을 제외한 항목 파일만 셉니다.
///
/// 모든 파일 연산은 actor 안에서 직렬화됩니다. 큰 파일은 `store(data:)`
/// 대신 내려받은 임시 파일을 `adopt(fileAt:itemID:fileExtension:)`로
/// 이동시켜 복사 비용을 피하세요.
public actor PlaybackCacheStore {
    private struct StoredEntry: Sendable {
        var key: String
        var url: URL
        var byteCount: Int64
        var lastAccessAt: Date
        var isSymbolicLink: Bool
    }

    private static let entryPrefix = "entry-"
    private static let settingsFileName = "settings.json"

    private let directoryURL: URL
    private let locationDescription: String?
    /// 테스트에서 작은 상한으로 축출을 검증하기 위한 내부 오버라이드입니다.
    private let capacityByteCountOverride: Int64?
    private var settings: PlaybackCacheSettings

    /// 캐시 폴더를 지정해 저장소를 만듭니다. 폴더는 처음 쓸 때 만듭니다.
    /// `settings`가 `nil`이면 폴더에 저장된 설정을 읽고, 없거나 깨졌으면
    /// 기본값(10GB·1일)을 씁니다.
    public init(
        directoryURL: URL,
        settings: PlaybackCacheSettings? = nil,
        locationDescription: String? = nil
    ) {
        self.init(
            directoryURL: directoryURL,
            settings: settings,
            locationDescription: locationDescription,
            capacityByteCountOverride: nil
        )
    }

    init(
        directoryURL: URL,
        settings: PlaybackCacheSettings?,
        locationDescription: String?,
        capacityByteCountOverride: Int64?
    ) {
        self.directoryURL = directoryURL
        self.locationDescription = locationDescription
        self.capacityByteCountOverride = capacityByteCountOverride
        self.settings = settings
            ?? Self.loadSettings(from: directoryURL)
            ?? .default
    }

    /// App Group `Caches/playback` 저장소를 만듭니다.
    /// App Group 컨테이너를 얻을 수 없으면 기기 캐시 폴더로 물러납니다.
    public static func makeDefault(
        settings: PlaybackCacheSettings? = nil
    ) -> PlaybackCacheStore {
        let (url, description) = defaultDirectory()
        return PlaybackCacheStore(
            directoryURL: url,
            settings: settings,
            locationDescription: description
        )
    }

    /// 기본 캐시 폴더와 표시용 위치 설명입니다.
    public static func defaultDirectory() -> (url: URL, locationDescription: String) {
        #if os(iOS) || os(macOS)
            if let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: VaultMediaModule.appGroupIdentifier
            ) {
                let url = container
                    .appendingPathComponent("Caches", isDirectory: true)
                    .appendingPathComponent("playback", isDirectory: true)
                return (url, "App Group 캐시 · Caches/playback")
            }
        #endif
        let caches = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        let url = caches.appendingPathComponent("playback", isDirectory: true)
        return (url, "기기 캐시 · playback")
    }

    // MARK: - 설정과 상태

    public func currentSettings() -> PlaybackCacheSettings {
        settings
    }

    /// 위치·여유공간·사용량을 실제 파일 시스템에서 읽어 돌려줍니다.
    public func status() throws -> PlaybackCacheStatus {
        let entries = try scanEntries()
        let (free, total) = volumeSpace()
        return PlaybackCacheStatus(
            directoryPath: directoryURL.path,
            locationText: locationDescription ?? directoryURL.path,
            usedByteCount: entries.reduce(0) { $0 + $1.byteCount },
            entryCount: entries.count,
            capacity: settings.capacity,
            expiry: settings.expiry,
            capacityByteCount: effectiveCapacityByteCount,
            freeByteCount: free,
            totalVolumeByteCount: total
        )
    }

    /// 캐시 항목 파일들의 실제 바이트 합계입니다.
    public func usedByteCount() throws -> Int64 {
        try scanEntries().reduce(0) { $0 + $1.byteCount }
    }

    /// 설정을 바꾸고 저장한 뒤, 새 기준으로 즉시 정리합니다.
    @discardableResult
    public func updateSettings(
        _ newSettings: PlaybackCacheSettings,
        now: Date = Date()
    ) throws -> PlaybackCacheStatus {
        settings = newSettings
        try persistSettings()
        _ = try prune(now: now)
        return try status()
    }

    /// 상한만 바꿉니다(설정 화면 콜백용).
    @discardableResult
    public func updateCapacity(
        _ capacity: PlaybackCacheCapacity,
        now: Date = Date()
    ) throws -> PlaybackCacheStatus {
        var updated = settings
        updated.capacity = capacity
        return try updateSettings(updated, now: now)
    }

    /// 만료 기간만 바꿉니다(설정 화면 콜백용).
    @discardableResult
    public func updateExpiry(
        _ expiry: PlaybackCacheExpiry,
        now: Date = Date()
    ) throws -> PlaybackCacheStatus {
        var updated = settings
        updated.expiry = expiry
        return try updateSettings(updated, now: now)
    }

    // MARK: - 저장과 조회

    /// 데이터를 캐시에 저장하고 파일 URL을 반환합니다.
    /// 저장 후 만료·용량 기준으로 정리하므로, 상한보다 큰 항목은
    /// 저장하지 않고 `PlaybackCacheError.entryTooLarge`를 던집니다.
    @discardableResult
    public func store(
        data: Data,
        itemID: String,
        fileExtension: String,
        now: Date = Date()
    ) throws -> URL {
        try validateStorable(byteCount: Int64(data.count), itemID: itemID)
        try ensureDirectory()
        let destination = entryURL(itemID: itemID, fileExtension: fileExtension)
        do {
            try removeExistingEntries(forItemID: itemID, keeping: destination)
            try data.write(to: destination, options: [.atomic])
        } catch let error as PlaybackCacheError {
            throw error
        } catch {
            throw PlaybackCacheError.writeFailed
        }
        try finishStoring(at: destination, now: now)
        return destination
    }

    /// 이미 내려받은 파일을 복사해 캐시에 저장합니다.
    @discardableResult
    public func store(
        fileAt sourceURL: URL,
        itemID: String,
        fileExtension: String,
        now: Date = Date()
    ) throws -> URL {
        try importFile(
            at: sourceURL, itemID: itemID, fileExtension: fileExtension,
            now: now, move: false
        )
    }

    /// 내려받은 임시 파일을 이동해 캐시에 넣습니다(복사 없음).
    /// 성공하면 원본 임시 파일은 사라집니다.
    @discardableResult
    public func adopt(
        fileAt sourceURL: URL,
        itemID: String,
        fileExtension: String,
        now: Date = Date()
    ) throws -> URL {
        try importFile(
            at: sourceURL, itemID: itemID, fileExtension: fileExtension,
            now: now, move: true
        )
    }

    /// 캐시에 있으면 파일 URL을 반환하고 마지막 접근 시각을 갱신합니다.
    /// 만료된 항목은 지우고 `nil`을 반환합니다.
    public func cachedFileURL(itemID: String, now: Date = Date()) throws -> URL? {
        guard let entry = try scanEntries().first(where: { $0.key == key(forItemID: itemID) })
        else { return nil }
        let cutoff = now.addingTimeInterval(-settings.expiry.timeInterval)
        if entry.isSymbolicLink || entry.lastAccessAt <= cutoff {
            try removeEntryFile(entry)
            return nil
        }
        // touch 실패는 조회 실패로 취급하지 않습니다.
        try? FileManager.default.setAttributes(
            [.modificationDate: now], ofItemAtPath: entry.url.path
        )
        return entry.url
    }

    /// 만료 여부를 따지지 않고 캐시 파일이 있는지만 확인합니다.
    public func contains(itemID: String) throws -> Bool {
        try scanEntries().contains { $0.key == key(forItemID: itemID) && !$0.isSymbolicLink }
    }

    /// 한 항목을 지웁니다. 지웠으면 `true`입니다.
    @discardableResult
    public func remove(itemID: String) throws -> Bool {
        let entries = try scanEntries().filter { $0.key == key(forItemID: itemID) }
        for entry in entries {
            try removeEntryFile(entry)
        }
        return !entries.isEmpty
    }

    /// 모든 캐시 항목을 비우고 비운 바이트 수를 반환합니다.
    /// 설정 파일과 캐시 폴더 밖 파일은 건드리지 않습니다.
    @discardableResult
    public func clear() throws -> Int64 {
        var freed: Int64 = 0
        for entry in try scanEntries() {
            try removeEntryFile(entry)
            freed += entry.byteCount
        }
        return freed
    }

    /// 만료된 항목 먼저, 그다음 용량 초과분을 오래된 순으로 지웁니다.
    @discardableResult
    public func prune(now: Date = Date()) throws -> PlaybackCachePruneResult {
        let entries = try scanEntries()
        // 심볼릭 링크는 실제 캐시 파일이 아니므로 항상 제거합니다.
        var remaining: [StoredEntry] = []
        var removedCount = 0
        var freed: Int64 = 0
        for entry in entries {
            if entry.isSymbolicLink {
                try removeEntryFile(entry)
                removedCount += 1
            } else {
                remaining.append(entry)
            }
        }

        let expiredKeys = expiredEntryKeys(in: remaining, now: now)

        var survivors: [StoredEntry] = []
        for entry in remaining {
            if expiredKeys.contains(entry.key) {
                try removeEntryFile(entry)
                removedCount += 1
                freed += entry.byteCount
            } else {
                survivors.append(entry)
            }
        }

        let eviction = try evictOverCapacity(survivors)
        survivors = eviction.survivors
        removedCount += eviction.result.removedEntryCount
        freed += eviction.result.freedByteCount

        return PlaybackCachePruneResult(
            removedEntryCount: removedCount,
            freedByteCount: freed,
            remainingByteCount: survivors.reduce(0) { $0 + $1.byteCount }
        )
    }
}

// MARK: - 내부 구현

private extension PlaybackCacheStore {
    private var effectiveCapacityByteCount: Int64? {
        capacityByteCountOverride ?? settings.capacity.byteCount
    }

    private func key(forItemID itemID: String) -> String {
        SHA256Digest.hexDigest(of: Data(itemID.utf8))
    }

    private func entryURL(itemID: String, fileExtension: String) -> URL {
        let ext = Self.sanitizedExtension(fileExtension)
        return directoryURL.appendingPathComponent(
            "\(Self.entryPrefix)\(key(forItemID: itemID)).\(ext)",
            isDirectory: false
        )
    }

    /// 확장자는 영숫자만 남기고 최대 10자로 자릅니다. 비면 `dat`입니다.
    private static func sanitizedExtension(_ fileExtension: String) -> String {
        let normalized = MediaContentTypes.normalizedExtension(fileExtension)
        let filtered = normalized.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let trimmed = String(filtered.prefix(10))
        return trimmed.isEmpty ? "dat" : trimmed
    }

    private func validateStorable(byteCount: Int64, itemID: String) throws {
        if let capacity = effectiveCapacityByteCount, byteCount > capacity {
            throw PlaybackCacheError.entryTooLarge
        }
        // 교체될 기존 항목 크기는 여유 공간 계산에서 빼 줍니다.
        let existing = (try? scanEntries())?
            .filter { $0.key == key(forItemID: itemID) }
            .reduce(Int64(0)) { $0 + $1.byteCount } ?? 0
        if let free = volumeSpace().free, byteCount - existing > free {
            throw PlaybackCacheError.insufficientFreeSpace
        }
    }

    private func importFile(
        at sourceURL: URL,
        itemID: String,
        fileExtension: String,
        now: Date,
        move: Bool
    ) throws -> URL {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        } catch {
            throw PlaybackCacheError.writeFailed
        }
        let byteCount = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        try validateStorable(byteCount: byteCount, itemID: itemID)
        try ensureDirectory()
        let destination = entryURL(itemID: itemID, fileExtension: fileExtension)
        do {
            try removeExistingEntries(forItemID: itemID, keeping: destination)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            if move {
                try FileManager.default.moveItem(at: sourceURL, to: destination)
            } else {
                try FileManager.default.copyItem(at: sourceURL, to: destination)
            }
        } catch let error as PlaybackCacheError {
            throw error
        } catch {
            throw PlaybackCacheError.writeFailed
        }
        try finishStoring(at: destination, now: now)
        return destination
    }

    private func finishStoring(at destination: URL, now: Date) throws {
        try? FileManager.default.setAttributes(
            [.modificationDate: now], ofItemAtPath: destination.path
        )
        _ = try prune(now: now)
        // 정리 과정에서 방금 저장한 파일이 사라졌다면 저장 실패로 알립니다.
        guard FileManager.default.fileExists(atPath: destination.path) else {
            throw PlaybackCacheError.entryTooLarge
        }
    }

    /// 같은 항목의 옛 확장자 파일을 지웁니다(중복 항목 방지).
    private func removeExistingEntries(forItemID itemID: String, keeping: URL) throws {
        let stale = try scanEntries().filter {
            $0.key == key(forItemID: itemID) && $0.url.path != keeping.path
        }
        for entry in stale {
            try removeEntryFile(entry)
        }
    }

    private func ensureDirectory() throws {
        do {
            try FileManager.default.createDirectory(
                at: directoryURL, withIntermediateDirectories: true
            )
        } catch {
            throw PlaybackCacheError.directoryUnavailable
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: directoryURL.path, isDirectory: &isDirectory
        ), isDirectory.boolValue else {
            throw PlaybackCacheError.directoryUnavailable
        }
    }

    /// 캐시 폴더의 항목 파일만 읽습니다. 폴더가 없으면 빈 목록입니다.
    /// 설정 파일·임시 파일·하위 폴더는 사용량에서 제외합니다.
    private func scanEntries() throws -> [StoredEntry] {
        guard FileManager.default.fileExists(atPath: directoryURL.path) else {
            return []
        }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
        } catch {
            throw PlaybackCacheError.directoryUnavailable
        }
        var entries: [StoredEntry] = []
        for name in names {
            guard let key = Self.entryKey(fromFileName: name) else { continue }
            let url = directoryURL.appendingPathComponent(name, isDirectory: false)
            let isLink = (try? FileManager.default.destinationOfSymbolicLink(
                atPath: url.path
            )) != nil
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let type = attributes?[.type] as? FileAttributeType
            // 하위 폴더는 캐시 항목이 아니므로 건드리지 않습니다.
            if !isLink, type != .typeRegular {
                continue
            }
            entries.append(
                StoredEntry(
                    key: key,
                    url: url,
                    byteCount: isLink
                        ? 0
                        : (attributes?[.size] as? NSNumber)?.int64Value ?? 0,
                    lastAccessAt: attributes?[.modificationDate] as? Date
                        ?? Date(timeIntervalSince1970: 0),
                    isSymbolicLink: isLink
                )
            )
        }
        return entries
    }

    /// `entry-<64자 hex>.<확장자>` 파일 이름에서 키를 뽑습니다.
    private static func entryKey(fromFileName name: String) -> String? {
        guard name.hasPrefix(entryPrefix) else { return nil }
        let rest = name.dropFirst(entryPrefix.count)
        guard let dot = rest.firstIndex(of: ".") else { return nil }
        let key = String(rest[..<dot])
        guard key.count == 64,
              key.allSatisfy({ $0.isNumber || ("a" ... "f").contains($0) })
        else { return nil }
        return key
    }

    private func removeEntryFile(_ entry: StoredEntry) throws {
        do {
            try FileManager.default.removeItem(at: entry.url)
        } catch {
            // 이미 사라진 파일은 제거된 것으로 봅니다.
            if FileManager.default.fileExists(atPath: entry.url.path) {
                throw PlaybackCacheError.writeFailed
            }
        }
    }

    /// 캐시 폴더가 있는 볼륨의 여유/전체 공간입니다.
    /// 폴더가 아직 없으면 존재하는 상위 폴더 기준으로 잽니다.
    private func volumeSpace() -> (free: Int64?, total: Int64?) {
        var candidate = directoryURL
        while !FileManager.default.fileExists(atPath: candidate.path) {
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { break }
            candidate = parent
        }
        guard let attributes = try? FileManager.default.attributesOfFileSystem(
            forPath: candidate.path
        ) else {
            return (nil, nil)
        }
        let free = (attributes[.systemFreeSize] as? NSNumber)?.int64Value
        let total = (attributes[.systemSize] as? NSNumber)?.int64Value
        return (free, total)
    }

    private func persistSettings() throws {
        try ensureDirectory()
        do {
            let data = try JSONEncoder().encode(settings)
            try data.write(
                to: directoryURL.appendingPathComponent(Self.settingsFileName),
                options: [.atomic]
            )
        } catch let error as PlaybackCacheError {
            throw error
        } catch {
            throw PlaybackCacheError.writeFailed
        }
    }

    private static func loadSettings(from directoryURL: URL) -> PlaybackCacheSettings? {
        let url = directoryURL.appendingPathComponent(settingsFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PlaybackCacheSettings.self, from: data)
    }

    /// 만료 기준을 지난 항목 키입니다. 미래 시각으로 찍힌 항목이 방금
    /// 저장한 항목보다 오래 버티지 않도록 마지막 접근 시각을 현재로
    /// 잘라 VaultCore 정책에 넘깁니다.
    private func expiredEntryKeys(in entries: [StoredEntry], now: Date) -> Set<String> {
        let policyEntries = entries.map {
            PlaybackCacheEntry(
                itemID: $0.key,
                byteCount: $0.byteCount,
                lastAccessAt: min($0.lastAccessAt, now)
            )
        }
        return Set(
            PlaybackCachePolicy.entriesToEvict(
                entries: policyEntries,
                capacity: .unlimited,
                expiry: settings.expiry,
                now: now
            ).map(\.itemID)
        )
    }

    /// 용량 상한을 넘는 만큼 오래된 순(LRU)으로 지웁니다.
    private func evictOverCapacity(
        _ survivors: [StoredEntry]
    ) throws -> (survivors: [StoredEntry], result: PlaybackCachePruneResult) {
        guard let capacity = effectiveCapacityByteCount else {
            let result = PlaybackCachePruneResult(
                removedEntryCount: 0,
                freedByteCount: 0,
                remainingByteCount: survivors.reduce(0) { $0 + $1.byteCount }
            )
            return (survivors, result)
        }
        var total = survivors.reduce(Int64(0)) { $0 + $1.byteCount }
        let lruOrder = survivors.sorted {
            if $0.lastAccessAt != $1.lastAccessAt {
                return $0.lastAccessAt < $1.lastAccessAt
            }
            return $0.key < $1.key
        }
        var evictedKeys = Set<String>()
        var freed: Int64 = 0
        for entry in lruOrder where total > capacity {
            try removeEntryFile(entry)
            evictedKeys.insert(entry.key)
            freed += entry.byteCount
            total -= entry.byteCount
        }
        let remaining = survivors.filter { !evictedKeys.contains($0.key) }
        let result = PlaybackCachePruneResult(
            removedEntryCount: evictedKeys.count,
            freedByteCount: freed,
            remainingByteCount: remaining.reduce(0) { $0 + $1.byteCount }
        )
        return (remaining, result)
    }
}
