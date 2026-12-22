import Foundation
import VaultCrypto

/// 안전 백업을 만드는 이유입니다.
public enum BackupReason: String, Codable, Sendable {
    case daily
    case newBuild = "new-build"
    case beforeRestore = "before-restore"
    case manual
}

/// 백업 대상인 로컬 상태 파일 하나입니다. 이름은 경로가 아닌 파일명만 허용합니다.
public struct LocalStateFile: Equatable, Sendable {
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name.precomposedStringWithCanonicalMapping
        self.data = data
    }
}

/// 백업 스냅샷의 메타데이터입니다. `sha256Hex`는 매니페스트 전체의 해시입니다.
public struct BackupSnapshotMetadata: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var reason: BackupReason
    public var createdAt: Date
    public var totalBytes: Int64
    public var fileCount: Int
    public var sha256Hex: String

    public init(
        id: String,
        reason: BackupReason,
        createdAt: Date,
        totalBytes: Int64,
        fileCount: Int,
        sha256Hex: String
    ) {
        self.id = id
        self.reason = reason
        self.createdAt = createdAt
        self.totalBytes = totalBytes
        self.fileCount = fileCount
        self.sha256Hex = sha256Hex
    }
}

/// 안전 백업 오류입니다. 사용자에게 그대로 보여줄 수 있는 한국어 문구입니다.
public enum SafetyBackupError: Error, Equatable, Sendable, LocalizedError {
    case unsafeFileName(String)
    case duplicateFileName(String)
    case emptyBackup
    case fileTooLarge(name: String, byteCount: Int64)
    case backupTooLarge(totalBytes: Int64)
    case insufficientFreeSpace
    case snapshotNotFound(String)
    case corruptedSnapshot(String)

    public var errorDescription: String? {
        switch self {
        case .unsafeFileName:
            "백업할 수 없는 파일 이름이 포함되어 있습니다."
        case .duplicateFileName:
            "같은 이름의 상태 파일이 중복되어 백업을 중단했습니다."
        case .emptyBackup:
            "백업할 상태 파일이 없습니다."
        case .fileTooLarge:
            "상태 파일 하나가 너무 커서 안전 백업을 만들 수 없습니다."
        case .backupTooLarge:
            "상태 파일 전체 크기가 너무 커서 안전 백업을 만들 수 없습니다."
        case .insufficientFreeSpace:
            "기기 여유 공간이 부족해 안전 백업을 만들 수 없습니다."
        case .snapshotNotFound:
            "선택한 백업을 찾을 수 없습니다."
        case .corruptedSnapshot:
            "백업이 손상되어 복원할 수 없습니다."
        }
    }
}

/// 상태 파일의 무결성 검사 결과입니다.
public enum StateFileHealth: Equatable, Sendable {
    case ok
    case bad
    case other
}

/// 확장자와 내용으로 상태 파일이 정상인지 검사합니다.
///
/// - JSON/plist는 파싱 가능하면 `ok`, 빈 파일이나 깨진 내용은 `bad`입니다.
/// - SQLite 데이터베이스는 헤더 시그니처로, 텍스트는 UTF-8 유효성으로 판단합니다.
/// - 알 수 없는 확장자는 판단하지 않고 `other`를 반환합니다.
public func checkStateFileHealth(name: String, data: Data) -> StateFileHealth {
    if data.isEmpty {
        return .bad
    }
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "json":
        return (try? JSONSerialization.jsonObject(with: data)) != nil ? .ok : .bad
    case "plist":
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) != nil ? .ok : .bad
    case "sqlite", "sqlite3", "db":
        let header = Data("SQLite format 3\u{0}".utf8)
        return data.starts(with: header) ? .ok : .bad
    case "txt", "log", "md":
        return String(data: data, encoding: .utf8) != nil ? .ok : .bad
    case "":
        return (try? JSONSerialization.jsonObject(with: data)) != nil ? .ok : .other
    default:
        return .other
    }
}

/// 전체 복호화 백업의 규모 계획입니다.
public struct DecryptedBackupPlan: Equatable, Sendable {
    public var fileCount: Int
    public var totalBytes: Int64

    public init(fileCount: Int, totalBytes: Int64) {
        self.fileCount = fileCount
        self.totalBytes = totalBytes
    }
}

/// 폴더를 제외한 파일 수와 총 바이트로 전체 복호화 백업 계획을 만듭니다.
public func makeDecryptedBackupPlan(items: [VaultItemSummary]) -> DecryptedBackupPlan {
    let files = items.filter { !$0.isDirectory }
    return DecryptedBackupPlan(
        fileCount: files.count,
        totalBytes: files.reduce(Int64(0)) { $0 + max(0, $1.size) }
    )
}

/// 매니페스트에 기록되는 파일 항목입니다.
private struct BackupManifestEntry: Codable, Equatable, Sendable {
    var name: String
    var byteCount: Int64
    var sha256Hex: String
}

/// 스냅샷 디렉터리에 저장되는 매니페스트입니다.
private struct BackupManifest: Codable, Equatable, Sendable {
    var metadata: BackupSnapshotMetadata
    var entries: [BackupManifestEntry]
}

/// 로컬 상태 파일의 안전 백업 저장소입니다.
///
/// 스냅샷마다 하위 디렉터리를 만들고 파일 본문과 SHA-256 매니페스트를 함께 저장합니다.
/// 색인/캐시처럼 다시 만들 수 있는 파일은 백업에서 제외합니다.
public struct SafetyBackupStore: Sendable {
    /// 검증 통과 백업 중 최소 이 개수만큼은 정리(prune)에서도 보호합니다.
    public static let minimumProtectedGoodSnapshots = 3

    private let directory: URL
    private let maxSnapshots: Int
    private let maxTotalBytes: Int64
    private let maxFileBytes: Int64
    private let minFreeBytes: Int64
    private let freeBytesProvider: @Sendable () -> Int64

    public init(
        directory: URL,
        maxSnapshots: Int = 14,
        maxTotalBytes: Int64 = 50_000_000,
        maxFileBytes: Int64 = 20_000_000,
        minFreeBytes: Int64 = 32_000_000,
        freeBytesProvider: @escaping @Sendable () -> Int64 = { Int64.max }
    ) {
        self.directory = directory
        self.maxSnapshots = max(1, maxSnapshots)
        self.maxTotalBytes = maxTotalBytes
        self.maxFileBytes = maxFileBytes
        self.minFreeBytes = minFreeBytes
        self.freeBytesProvider = freeBytesProvider
    }

    /// 새 스냅샷을 만들고 메타데이터를 반환합니다.
    public func createSnapshot(
        reason: BackupReason,
        files: [LocalStateFile],
        now: Date
    ) throws -> BackupSnapshotMetadata {
        let included = try validatedIncludedFiles(files)
        let totalBytes = included.reduce(Int64(0)) { $0 + Int64($1.data.count) }
        guard totalBytes <= maxTotalBytes else {
            throw SafetyBackupError.backupTooLarge(totalBytes: totalBytes)
        }
        guard freeBytesProvider() - totalBytes >= minFreeBytes else {
            throw SafetyBackupError.insufficientFreeSpace
        }

        let entries = included.map { file in
            BackupManifestEntry(
                name: file.name,
                byteCount: Int64(file.data.count),
                sha256Hex: SHA256Digest.hexDigest(of: file.data)
            )
        }
        let metadata = BackupSnapshotMetadata(
            id: Self.makeSnapshotID(reason: reason, now: now),
            reason: reason,
            createdAt: now,
            totalBytes: totalBytes,
            fileCount: included.count,
            sha256Hex: Self.manifestDigest(entries: entries)
        )
        let manifest = BackupManifest(metadata: metadata, entries: entries)

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let stagingURL = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        let snapshotURL = directory.appendingPathComponent(metadata.id, isDirectory: true)
        do {
            try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
            for (index, file) in included.enumerated() {
                try file.data.write(to: stagingURL.appendingPathComponent(Self.blobName(index: index)))
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(manifest).write(to: stagingURL.appendingPathComponent("manifest.json"))
            try fileManager.moveItem(at: stagingURL, to: snapshotURL)
        } catch {
            try? fileManager.removeItem(at: stagingURL)
            throw error
        }
        return metadata
    }

    /// 백업 대상 파일을 검증하고 제외 규칙을 적용합니다.
    private func validatedIncludedFiles(
        _ files: [LocalStateFile]
    ) throws -> [LocalStateFile] {
        var seenNames = Set<String>()
        var included: [LocalStateFile] = []
        for file in files {
            try validateFileName(file.name)
            guard seenNames.insert(file.name).inserted else {
                throw SafetyBackupError.duplicateFileName(file.name)
            }
            if Self.isExcludedFromBackup(name: file.name) {
                continue
            }
            let byteCount = Int64(file.data.count)
            guard byteCount <= maxFileBytes else {
                throw SafetyBackupError.fileTooLarge(name: file.name, byteCount: byteCount)
            }
            included.append(file)
        }
        guard !included.isEmpty else {
            throw SafetyBackupError.emptyBackup
        }
        return included
    }

    /// 지금 저절로 만들어야 할 백업의 이유입니다. 오늘 것이 온전히 있으면 `nil`입니다.
    ///
    /// `lastBuild`는 마지막으로 저절로 백업한 앱 빌드입니다. 다르면 새 빌드의 첫 실행입니다.
    public func automaticReason(
        build: String,
        lastBuild: String?,
        now: Date,
        calendar: Calendar = .current
    ) throws -> BackupReason? {
        if build != lastBuild {
            return .newBuild
        }
        let hasToday = try listSnapshots().contains { snapshot in
            calendar.isDate(snapshot.createdAt, inSameDayAs: now) && verify(snapshotID: snapshot.id)
        }
        return hasToday ? nil : .daily
    }

    /// 스냅샷을 모두 지웁니다. 로그아웃할 때 씁니다.
    public func removeAll() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    /// 저장된 스냅샷을 최신순으로 반환합니다. 매니페스트가 깨진 스냅샷은 제외합니다.
    public func listSnapshots() throws -> [BackupSnapshotMetadata] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else {
            return []
        }
        let children = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey]
        )
        var snapshots: [BackupSnapshotMetadata] = []
        for child in children where !child.lastPathComponent.hasPrefix(".staging-") {
            if let manifest = try? loadManifest(snapshotID: child.lastPathComponent) {
                snapshots.append(manifest.metadata)
            }
        }
        return snapshots.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id > rhs.id
        }
    }

    /// 매니페스트와 파일 본문의 SHA-256이 모두 일치하는지 검증합니다.
    public func verify(snapshotID: String) -> Bool {
        guard let manifest = try? loadManifest(snapshotID: snapshotID) else {
            return false
        }
        return isIntact(manifest: manifest)
    }

    /// 스냅샷의 파일들을 복원합니다. 손상된 스냅샷은 오류를 던집니다.
    public func restoreFiles(snapshotID: String) throws -> [LocalStateFile] {
        let manifest: BackupManifest
        do {
            manifest = try loadManifest(snapshotID: snapshotID)
        } catch {
            throw SafetyBackupError.snapshotNotFound(snapshotID)
        }
        guard isIntact(manifest: manifest) else {
            throw SafetyBackupError.corruptedSnapshot(snapshotID)
        }
        let snapshotURL = directory.appendingPathComponent(snapshotID, isDirectory: true)
        return try manifest.entries.enumerated().map { index, entry in
            let data = try Data(contentsOf: snapshotURL.appendingPathComponent(Self.blobName(index: index)))
            return LocalStateFile(name: entry.name, data: data)
        }
    }

    /// 최신 `maxSnapshots`개만 남기고 오래된 스냅샷을 지웁니다.
    ///
    /// 단, 검증을 통과한 양호한 백업은 최신순으로 최소 3개까지 보호하므로,
    /// 최신 스냅샷들이 손상됐어도 복원 가능한 백업이 모두 사라지지 않습니다.
    /// 삭제한 스냅샷 ID 목록을 반환합니다.
    @discardableResult
    public func prune() throws -> [String] {
        let snapshots = try listSnapshots()
        var keepIDs = Set(snapshots.prefix(maxSnapshots).map(\.id))
        var protectedGoodCount = 0
        for snapshot in snapshots where protectedGoodCount < Self.minimumProtectedGoodSnapshots {
            if verify(snapshotID: snapshot.id) {
                keepIDs.insert(snapshot.id)
                protectedGoodCount += 1
            }
        }
        var removedIDs: [String] = []
        for snapshot in snapshots where !keepIDs.contains(snapshot.id) {
            try FileManager.default.removeItem(
                at: directory.appendingPathComponent(snapshot.id, isDirectory: true)
            )
            removedIDs.append(snapshot.id)
        }
        return removedIDs
    }

    /// 색인/캐시/썸네일처럼 다시 만들 수 있는 파일인지 판단합니다.
    static func isExcludedFromBackup(name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.contains("index") || lowered.contains("cache") || lowered.contains("thumbnail")
    }

    private func validateFileName(_ name: String) throws {
        let isUnsafe = name.isEmpty
            || name == "."
            || name == ".."
            || name.contains("/")
            || name.contains("\\")
            || name.contains("\0")
            || name.hasPrefix(".staging-")
        if isUnsafe {
            throw SafetyBackupError.unsafeFileName(name)
        }
    }

    private func loadManifest(snapshotID: String) throws -> BackupManifest {
        guard !snapshotID.contains("/"), !snapshotID.contains("..") else {
            throw SafetyBackupError.snapshotNotFound(snapshotID)
        }
        let manifestURL = directory
            .appendingPathComponent(snapshotID, isDirectory: true)
            .appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: manifestURL)
        return try JSONDecoder().decode(BackupManifest.self, from: data)
    }

    private func isIntact(manifest: BackupManifest) -> Bool {
        let metadata = manifest.metadata
        guard metadata.fileCount == manifest.entries.count,
              metadata.totalBytes == manifest.entries.reduce(Int64(0), { $0 + $1.byteCount }),
              metadata.sha256Hex == Self.manifestDigest(entries: manifest.entries)
        else {
            return false
        }
        let snapshotURL = directory.appendingPathComponent(metadata.id, isDirectory: true)
        for (index, entry) in manifest.entries.enumerated() {
            let blobURL = snapshotURL.appendingPathComponent(Self.blobName(index: index))
            guard let data = try? Data(contentsOf: blobURL),
                  Int64(data.count) == entry.byteCount,
                  SHA256Digest.hexDigest(of: data) == entry.sha256Hex
            else {
                return false
            }
        }
        return true
    }

    private static func blobName(index: Int) -> String {
        "\(index).blob"
    }

    private static func manifestDigest(entries: [BackupManifestEntry]) -> String {
        let canonical = entries
            .map { "\($0.name)\u{0}\($0.byteCount)\u{0}\($0.sha256Hex)" }
            .joined(separator: "\n")
        return SHA256Digest.hexDigest(of: Data(canonical.utf8))
    }

    private static func makeSnapshotID(reason: BackupReason, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        let stamp = formatter.string(from: now)
        return "\(stamp)-\(reason.rawValue)-\(UUID().uuidString.lowercased())"
    }
}
