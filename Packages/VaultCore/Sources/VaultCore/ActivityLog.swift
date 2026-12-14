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
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return "\(formatter.string(from: timestamp)) "
            + "[\(category.rawValue)/\(level.rawValue)] \(message)"
    }
}

/// 크기 상한이 있는 순환 활동 로그 저장소입니다.
///
/// - 앱 컨테이너 안 파일에 JSON으로 남겨 앱을 다시 켜도 유지됩니다.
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
    /// 한 줄 메시지 길이 상한입니다.
    public static let maxMessageLength = 500

    private let fileURL: URL
    private let maxEntries: Int
    private let maxBytes: Int
    private let builder = DiagnosticReportBuilder()
    private var entries: [ActivityLogEntry]

    public init(
        fileURL: URL,
        maxEntries: Int = ActivityLogStore.defaultMaxEntries,
        maxBytes: Int = ActivityLogStore.defaultMaxBytes
    ) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1, maxBytes)
        entries = Self.loadEntries(from: fileURL)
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
        entries.append(
            ActivityLogEntry(
                timestamp: now,
                category: category,
                level: level,
                message: trimmed
            )
        )
        trimToLimits()
        persist()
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
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - 내부

    private func trimToLimits() {
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        var totalBytes = entries.reduce(0) { $0 + $1.formattedLine.utf8.count + 1 }
        while totalBytes > maxBytes, entries.count > 1 {
            totalBytes -= entries[0].formattedLine.utf8.count + 1
            entries.removeFirst()
        }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: [.atomic])
    }

    private static func loadEntries(from fileURL: URL) -> [ActivityLogEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ActivityLogEntry].self, from: data)) ?? []
    }
}
