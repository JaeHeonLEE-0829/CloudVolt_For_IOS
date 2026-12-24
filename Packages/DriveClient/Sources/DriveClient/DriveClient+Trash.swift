import Foundation

/// 휴지통을 나눠 읽는 조각입니다. 수정 시각 `from` 이상 `to` 미만이고, 없는 쪽은 끝이 없습니다.
public struct DriveListSlice: Equatable, Sendable {
    /// 먼저 읽을수록 다른 항목이 어디에 있던 것인지 빨리 알 수 있는 순서입니다.
    public enum Kind: Int, Sendable {
        case trashedFolders
        /// 휴지통 항목의 원래 위치를 한꺼번에 알아낼 때 읽는 살아 있는 폴더입니다.
        case liveFolders
        case trashedFiles
    }

    public var kind: Kind
    public var from: Date?
    public var to: Date?

    public init(_ kind: Kind, from: Date? = nil, to: Date? = nil) {
        self.kind = kind
        self.from = from
        self.to = to
    }

    /// 동시에 읽을 수 있게 넷으로 나눕니다. 최신 조각이 먼저이고 빈틈이나 겹침이 없습니다.
    /// 더 나눌 수 없으면 자신만 돌려줍니다.
    public func split(now: Date = Date()) -> [DriveListSlice] {
        let day: TimeInterval = 86_400
        // 초 단위로 끊어야 양쪽 조각이 똑같은 글자의 시각을 씁니다.
        let end = floor((to ?? now).timeIntervalSince1970)
        let start = ceil(from?.timeIntervalSince1970 ?? 946_684_800)
        guard end - start >= 60 else {
            return [self]
        }
        let cuts = if from == nil, to == nil {
            [end - 4 * 365 * day, end - 365 * day, end - 30 * day]
        } else {
            (1 ... 3).map { start + floor((end - start) * Double($0) / 4) }
        }
        let bounds = [from] + cuts.map { Date(timeIntervalSince1970: $0) } + [to]
        return zip(bounds, bounds.dropFirst())
            .map { DriveListSlice(kind, from: $0, to: $1) }
            .reversed()
    }

    var query: String {
        var clauses = [
            "trashed = \(kind != .liveFolders)",
            "mimeType \(kind == .trashedFiles ? "!=" : "=") '\(DriveFile.folderMimeType)'",
        ]
        if let from {
            clauses.append("modifiedTime >= '\(DriveDateCoding.format(from))'")
        }
        if let to {
            clauses.append("modifiedTime < '\(DriveDateCoding.format(to))'")
        }
        return clauses.joined(separator: " and ")
    }
}

public extension DriveClient {
    /// 조각의 한 페이지를 읽습니다.
    ///
    /// Drive `files.list`의 `orderBy` 유효 키에 `trashedTime`이 없어(보내면 400)
    /// 정렬 키를 보내지 않습니다. 이 목록은 계정 전체를 담으므로 정렬과
    /// 보관함 범위로 좁히는 일은 호출자(`VaultTrashEngine`)가 합니다.
    /// 계정 전체 휴지통을 비우는 API는 의도적으로 제공하지 않습니다.
    func listPage(of slice: DriveListSlice, pageToken: String? = nil) async throws -> DriveFileListResponse {
        try await listFiles(
            options: DriveListOptions(
                additionalQuery: slice.query,
                pageToken: pageToken,
                orderBy: nil,
                fields: "nextPageToken,incompleteSearch,files(id,name,mimeType,size,modifiedTime,"
                    + "parents,trashed,trashedTime,explicitlyTrashed)"
            )
        )
    }
}

/// 요청 시작 사이에 간격을 둡니다. Drive는 계정 전체가 초당 약 16회를 넘으면 1분쯤 막습니다.
public actor DriveRequestPace {
    /// 앱의 다른 화면이 쓸 몫을 남겨 초당 10회까지만 보냅니다.
    public static let trash = DriveRequestPace(interval: .milliseconds(100))

    private let interval: Duration
    private var next = ContinuousClock.now

    public init(interval: Duration) {
        self.interval = interval
    }

    public func wait() async throws {
        let start = max(next, .now)
        next = start + interval
        try await Task.sleep(until: start, clock: .continuous)
    }
}
