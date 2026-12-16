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
public struct ShareUploadQueue: Sendable {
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
    public func enqueue(
        movingFileAt url: URL,
        fileName: String,
        targetFolderPath: String,
        now: Date
    ) throws -> SharedItemRecord {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try enqueue(
            fileName: fileName,
            byteCount: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            targetFolderPath: targetFolderPath,
            now: now
        ) { try FileManager.default.moveItem(at: url, to: $0) }
    }

    private func enqueue(
        fileName: String,
        byteCount: Int64,
        targetFolderPath: String,
        now: Date,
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
            try encoder.encode(record).write(to: recordURL(id: id))
        } catch {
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
        guard !id.contains("/"), !id.contains("..") else {
            return
        }
        let fileManager = FileManager.default
        if let data = try? Data(contentsOf: recordURL(id: id)),
           let record = try? JSONDecoder().decode(SharedItemRecord.self, from: data)
        {
            try? fileManager.removeItem(at: directory.appendingPathComponent(record.stagedRelativePath))
        }
        try? fileManager.removeItem(at: recordURL(id: id))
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
