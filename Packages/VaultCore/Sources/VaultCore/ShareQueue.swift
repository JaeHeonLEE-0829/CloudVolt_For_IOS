// swiftlint:disable opening_brace
import Foundation

/// 공유 익스텐션이 스테이징해 둔 업로드 대기 항목입니다.
public struct SharedItemRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// NFC로 정규화된 파일명입니다.
    public var fileName: String
    public var byteCount: Int64
    /// 큐 디렉터리 기준 상대 경로입니다.
    public var stagedRelativePath: String
    public var targetFolderPath: String
    public var createdAt: Date

    public init(
        id: String,
        fileName: String,
        byteCount: Int64,
        stagedRelativePath: String,
        targetFolderPath: String,
        createdAt: Date
    ) {
        self.id = id
        self.fileName = fileName.precomposedStringWithCanonicalMapping
        self.byteCount = byteCount
        self.stagedRelativePath = stagedRelativePath
        self.targetFolderPath = targetFolderPath.precomposedStringWithCanonicalMapping
        self.createdAt = createdAt
    }
}

/// 공유 업로드 큐 오류입니다.
public enum ShareQueueError: Error, Equatable, Sendable, LocalizedError {
    case invalidFileName
    case stagedDataMissing(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFileName:
            "공유한 파일 이름이 올바르지 않습니다."
        case .stagedDataMissing:
            "공유한 파일 내용을 찾을 수 없습니다."
        }
    }
}

/// Share Extension이 App Group 컨테이너에 쌓아 두고, 본 앱이 꺼내 가는 업로드 큐입니다.
///
/// 항목마다 레코드 JSON과 스테이징된 본문 파일을 함께 저장합니다.
///
/// 익스텐션이 직접 올리는 동안에는 점유 파일(`<id>.claim`)을 두어 앱이 같은 항목을 올리지 않게 합니다.
public struct ShareUploadQueue: Sendable {
    /// 갱신하지 않은 점유가 유효한 시간(초)입니다. 익스텐션이 꺼지면 이만큼 뒤에 앱이 가져갑니다.
    public static let claimLifetime: TimeInterval = 60

    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// 공유된 파일을 큐에 넣고 레코드를 반환합니다.
    public func enqueue(
        fileName: String,
        data: Data,
        targetFolderPath: String,
        now: Date
    ) throws -> SharedItemRecord {
        try enqueue(
            fileName: fileName,
            byteCount: Int64(data.count),
            targetFolderPath: targetFolderPath,
            now: now
        ) { try data.write(to: $0) }
    }

    /// 파일을 큐로 옮겨 넣습니다. 내용을 메모리에 올리지 않아 큰 동영상도 됩니다.
    ///
    /// `claimed`면 넣은 쪽이 직접 올립니다. `renewClaim`으로 점유를 이어 가야 앱이 가져가지 않습니다.
    public func enqueue(
        movingFileAt url: URL,
        fileName: String,
        targetFolderPath: String,
        now: Date,
        claimed: Bool = false
    ) throws -> SharedItemRecord {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try enqueue(
            fileName: fileName,
            byteCount: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            targetFolderPath: targetFolderPath,
            now: now,
            claimed: claimed
        ) { try FileManager.default.moveItem(at: url, to: $0) }
    }

    private func enqueue(
        fileName: String,
        byteCount: Int64,
        targetFolderPath: String,
        now: Date,
        claimed: Bool = false,
        place: (URL) throws -> Void
    ) throws -> SharedItemRecord {
        let normalizedName = fileName
            .precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedName.isEmpty,
              normalizedName != ".",
              normalizedName != "..",
              !normalizedName.contains("/"),
              !normalizedName.contains("\\"),
              !normalizedName.contains("\0")
        else {
            throw ShareQueueError.invalidFileName
        }
        let id = UUID().uuidString.lowercased()
        let record = SharedItemRecord(
            id: id,
            fileName: normalizedName,
            byteCount: byteCount,
            stagedRelativePath: "\(id).staged",
            targetFolderPath: Self.normalizedFolderPath(targetFolderPath),
            createdAt: now
        )
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try place(directory.appendingPathComponent(record.stagedRelativePath))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            // 앱이 틈을 타 가져가지 않게 점유를 레코드보다 먼저 만듭니다.
            if claimed {
                try Data().write(to: claimURL(id: id))
                try fileManager.setAttributes([.modificationDate: now], ofItemAtPath: claimURL(id: id).path)
            }
            try encoder.encode(record).write(to: recordURL(id: id))
        } catch {
            try? fileManager.removeItem(at: claimURL(id: id))
            try? fileManager.removeItem(at: directory.appendingPathComponent(record.stagedRelativePath))
            throw error
        }
        return record
    }

    /// 아직 본 앱이 가져가지 않은 항목을 오래된 순으로 반환합니다.
    public func pending() throws -> [SharedItemRecord] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else {
            return []
        }
        let children = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var records: [SharedItemRecord] = []
        for child in children where child.pathExtension == "json" {
            if let data = try? Data(contentsOf: child),
               let record = try? JSONDecoder().decode(SharedItemRecord.self, from: data)
            {
                records.append(record)
            }
        }
        return records.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id < rhs.id
        }
    }

    /// 익스텐션이 올리고 있지 않은 항목만 반환합니다. 앱이 가져갈 때 씁니다.
    public func unclaimed(now: Date = Date()) throws -> [SharedItemRecord] {
        // 목록을 읽은 사이 익스텐션이 다 올린 항목은 레코드가 먼저 지워지므로 함께 봅니다.
        try pending().filter {
            !hasLiveClaim(id: $0.id, now: now) && FileManager.default.fileExists(atPath: recordURL(id: $0.id).path)
        }
    }

    /// 올리는 동안 점유를 이어 갑니다. `false`면 앱이 가져갔을 수 있으니 올리기를 그만둬야 합니다.
    public func renewClaim(id: String, now: Date = Date()) -> Bool {
        guard Self.isValidID(id), hasLiveClaim(id: id, now: now),
              FileManager.default.fileExists(atPath: recordURL(id: id).path)
        else {
            return false
        }
        // 파일을 다시 쓰지 않고 시각만 바꿔, 이미 푼 점유가 되살아나지 않게 합니다.
        return (try? FileManager.default.setAttributes(
            [.modificationDate: now],
            ofItemAtPath: claimURL(id: id).path
        )) != nil
    }

    /// 점유를 풀어 앱이 바로 가져가게 합니다.
    public func releaseClaim(id: String) {
        guard Self.isValidID(id) else {
            return
        }
        try? FileManager.default.removeItem(at: claimURL(id: id))
    }

    /// 스테이징된 파일 본문의 위치입니다.
    public func stagedFileURL(for record: SharedItemRecord) throws -> URL {
        let relativePath = record.stagedRelativePath
        let url = directory.appendingPathComponent(relativePath)
        guard !relativePath.hasPrefix("/"), !relativePath.split(separator: "/").contains(".."),
              FileManager.default.fileExists(atPath: url.path)
        else {
            throw ShareQueueError.stagedDataMissing(record.id)
        }
        return url
    }

    /// 본 앱이 항목을 가져갔음을 표시하고 레코드와 본문을 지웁니다.
    /// 이미 지워진 항목에 다시 호출해도 오류가 나지 않습니다.
    public func markHandedOff(id: String) throws {
        guard Self.isValidID(id) else {
            return
        }
        let fileManager = FileManager.default
        if let data = try? Data(contentsOf: recordURL(id: id)),
           let record = try? JSONDecoder().decode(SharedItemRecord.self, from: data)
        {
            try? fileManager.removeItem(at: directory.appendingPathComponent(record.stagedRelativePath))
        }
        try? fileManager.removeItem(at: recordURL(id: id))
        releaseClaim(id: id)
    }

    private func hasLiveClaim(id: String, now: Date) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: claimURL(id: id).path)
        guard let claimedAt = attributes?[.modificationDate] as? Date else {
            return false
        }
        // 시계가 뒤로 바뀌어 미래가 된 점유도 만료로 봅니다.
        return abs(now.timeIntervalSince(claimedAt)) < Self.claimLifetime
    }

    private static func isValidID(_ id: String) -> Bool {
        !id.contains("/") && !id.contains("..")
    }

    private func claimURL(id: String) -> URL {
        directory.appendingPathComponent("\(id).claim")
    }

    private func recordURL(id: String) -> URL {
        directory.appendingPathComponent("\(id).json")
    }

    private static func normalizedFolderPath(_ path: String) -> String {
        path
            .precomposedStringWithCanonicalMapping
            .split(separator: "/")
            .filter { $0 != "." && $0 != ".." }
            .joined(separator: "/")
    }
}

// swiftlint:enable opening_brace
