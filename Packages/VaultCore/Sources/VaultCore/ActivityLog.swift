import Foundation

/// 기기 안에 남는 활동 로그의 분류입니다(진단 리포트용, 이슈 #7).
public enum ActivityLogCategory: String, Codable, Sendable, CaseIterable {
    case app
    case setup
    case auth
    case drive
    case index
    case browser
    case transfer
    case fileProvider = "fileprovider"
    case share
}

/// 활동 로그 항목의 수준입니다.
public enum ActivityLogLevel: String, Codable, Sendable, CaseIterable {
    case info
    case warning
    case error
}

/// 활동 로그 한 줄입니다. 메시지는 기록 시점에 이미 마스킹된 값만 담습니다.
public struct ActivityLogEntry: Codable, Sendable, Equatable {
    public var timestamp: Date
    public var category: ActivityLogCategory
    public var level: ActivityLogLevel
    public var message: String

    public init(
        timestamp: Date,
        category: ActivityLogCategory,
        level: ActivityLogLevel,
        message: String
    ) {
        self.timestamp = timestamp
        self.category = category
        self.level = level
        self.message = message
    }

    /// 진단 리포트에 넣는 한 줄 표현입니다.
    public var formattedLine: String {
        "\(timestamp.formatted(.iso8601)) "
            + "[\(category.rawValue)/\(level.rawValue)] \(message)"
    }
}

/// 크기 상한이 있는 순환 활동 로그 저장소입니다.
///
/// - 앱 컨테이너 안 파일에 한 줄에 하나씩 JSON으로 덧붙여, 앱을 다시 켜도 유지됩니다.
///   App Group이 없어도(재서명 설치 등) 본 앱 로그는 동작하도록
///   호출 쪽이 앱 전용 디렉터리 경로를 넘기는 것을 전제합니다.
/// - 기록 시점에 한 번, 내보낼 때 한 번 더 마스킹합니다.
/// - 파일·폴더 이름, 토큰, 복구키트 본문 같은 값은 호출 쪽에서도
///   넣지 않아야 하며, 개수·상태·오류 코드만 적는 것이 원칙입니다.
/// - 앱이 스스로 어디로도 보내지 않습니다. 내보내기는 소유자가
///   진단 리포트 공유를 눌렀을 때만 일어납니다.
public actor ActivityLogStore {
    /// 기본 보관 줄 수 상한입니다.
    public static let defaultMaxEntries = 2_000
    /// 기본 보관 바이트 상한입니다(약 1MB).
    public static let defaultMaxBytes = 1_048_576
    /// 진단 리포트에 넣는 줄 수 상한입니다.
    public static let reportLineLimit = 1_000
    /// 한 줄 메시지 길이 상한입니다.
    public static let maxMessageLength = 500

    private let fileURL: URL
    private let maxEntries: Int
    private let maxBytes: Int
    private let builder = DiagnosticReportBuilder()
    private var entries: [ActivityLogEntry]
    private var totalBytes: Int
    /// 파일에 적힌 줄 수와 바이트입니다. `nil`이면 다음 기록 때 파일을 새로 씁니다.
    private var fileUsage: FileUsage?

    private struct FileUsage {
        var lines: Int
        var bytes: Int
    }

    public init(
        fileURL: URL,
        maxEntries: Int = ActivityLogStore.defaultMaxEntries,
        maxBytes: Int = ActivityLogStore.defaultMaxBytes
    ) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1, maxBytes)
        (entries, fileUsage) = Self.load(from: fileURL)
        totalBytes = entries.reduce(0) { $0 + Self.byteCount(of: $1) }
    }

    /// 마스킹을 거쳐 한 줄을 기록하고 파일에 남깁니다.
    ///
    /// 저장 실패는 앱 동작을 막지 않도록 조용히 무시합니다.
    /// 메모리 안 항목은 그대로 유지됩니다.
    public func record(
        category: ActivityLogCategory,
        level: ActivityLogLevel = .info,
        message: String,
        secrets: [String] = [],
        now: Date = Date()
    ) {
        let singleLine = message
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let masked = builder.maskedText(singleLine, secrets: secrets)
        let trimmed = String(masked.prefix(Self.maxMessageLength))
        let entry = ActivityLogEntry(
            timestamp: now,
            category: category,
            level: level,
            message: trimmed
        )
        entries.append(entry)
        totalBytes += Self.byteCount(of: entry)
        trimToLimits()
        persist(entry)
    }

    /// 보관 중인 항목 전체를 오래된 순으로 돌려줍니다.
    public func allEntries() -> [ActivityLogEntry] {
        entries
    }

    /// 최근 항목을 한 줄씩, 오래된 순으로 돌려줍니다.
    public func recentLines(limit: Int = 200) -> [String] {
        entries.suffix(max(0, limit)).map(\.formattedLine)
    }

    /// 내보내기용 텍스트입니다. 알려진 비밀값으로 한 번 더 마스킹합니다.
    public func exportText(limit: Int = 200, secrets: [String] = []) -> String {
        builder.maskedText(
            recentLines(limit: limit).joined(separator: "\n"),
            secrets: secrets
        )
    }

    /// 로그를 모두 지웁니다(파일 포함).
    public func clear() {
        entries = []
        totalBytes = 0
        fileUsage = nil
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - 내부

    private func trimToLimits() {
        while entries.count > maxEntries || (totalBytes > maxBytes && entries.count > 1) {
            totalBytes -= Self.byteCount(of: entries.removeFirst())
        }
    }

    private static func byteCount(of entry: ActivityLogEntry) -> Int {
        entry.formattedLine.utf8.count + 1
    }

    /// 새 줄만 덧붙입니다. 파일이 상한의 두 배로 커졌을 때만 전체를 다시 씁니다.
    ///
    /// 기록마다 전체를 다시 쓰면 로그가 찼을 때 한 줄에 1MB씩 쓰게 됩니다.
    private func persist(_ entry: ActivityLogEntry) {
        let hasRoom = fileUsage.map { $0.lines < maxEntries * 2 && $0.bytes < maxBytes * 2 } ?? false
        if hasRoom, let line = Self.encoded([entry]), append(line) {
            fileUsage?.lines += 1
            fileUsage?.bytes += line.count
            return
        }
        fileUsage = nil
        guard let data = Self.encoded(entries) else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        if (try? data.write(to: fileURL, options: [.atomic])) != nil {
            fileUsage = FileUsage(lines: entries.count, bytes: data.count)
        }
    }

    private func append(_ data: Data) -> Bool {
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return false }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    private static func encoded(_ entries: [ActivityLogEntry]) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        for entry in entries {
            guard let line = try? encoder.encode(entry) else { return nil }
            data.append(line)
            data.append(UInt8(ascii: "\n"))
        }
        return data
    }

    /// 0.2.28까지는 사진을 열고 저장한 일을 "종류 사진"으로 남겼습니다. 그 줄은 읽을 때 버립니다.
    private static func hasNoImageTrace(_ entry: ActivityLogEntry) -> Bool {
        !entry.message.contains("종류 사진")
    }

    private static func load(from fileURL: URL) -> ([ActivityLogEntry], FileUsage?) {
        guard let data = try? Data(contentsOf: fileURL) else { return ([], nil) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // 예전 버전은 배열 하나로 저장했습니다. 다음 기록 때 새 형식으로 바꿉니다.
        if let entries = try? decoder.decode([ActivityLogEntry].self, from: data) {
            return (entries.filter(hasNoImageTrace), nil)
        }
        let lines = data.split(separator: UInt8(ascii: "\n"))
        let entries = lines.compactMap { try? decoder.decode(ActivityLogEntry.self, from: $0) }
            .filter(hasNoImageTrace)
        // 쓰다가 앱이 꺼져 잘린 줄이 있으면 이어 붙이지 않고 새로 씁니다.
        let isIntact = entries.count == lines.count && data.last == UInt8(ascii: "\n")
        return (entries, isIntact ? FileUsage(lines: lines.count, bytes: data.count) : nil)
    }
}
