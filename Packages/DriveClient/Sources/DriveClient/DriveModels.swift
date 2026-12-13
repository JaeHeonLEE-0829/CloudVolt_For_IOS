import Foundation

/// Drive 날짜(ISO 8601, 소수초 포함/미포함 모두) 변환 도우미입니다.
enum DriveDateCoding {
    static func parse(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) {
            return date
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }

    static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

/// Drive API가 숫자를 문자열로 내려주는 필드(size, quota 등)를 읽습니다.
enum DriveInt64Coding {
    static func decode<Key: CodingKey>(from container: KeyedDecodingContainer<Key>, forKey key: Key) throws -> Int64? {
        if let string = try container.decodeIfPresent(String.self, forKey: key) {
            return Int64(string)
        }
        return try container.decodeIfPresent(Int64.self, forKey: key)
    }
}

/// Google Drive 파일/폴더 메타데이터입니다. 이름은 암호화된 원본 이름일 수 있습니다.
public struct DriveFile: Codable, Equatable, Identifiable, Sendable {
    public static let folderMimeType = "application/vnd.google-apps.folder"

    public var id: String
    public var name: String
    public var mimeType: String
    public var size: Int64?
    public var createdTime: Date?
    public var modifiedTime: Date?
    public var parents: [String]?
    public var trashed: Bool
    /// 휴지통에 들어간 시각입니다. 휴지통 항목이 아니면 `nil`입니다.
    public var trashedTime: Date?
    /// 사용자가 직접 휴지통에 넣었는지 여부입니다.
    /// 상위 폴더 삭제로 함께 들어간 항목은 `false`입니다.
    public var explicitlyTrashed: Bool
    public var md5Checksum: String?
    public var version: String?

    public var isFolder: Bool {
        mimeType == Self.folderMimeType
    }

    public init(
        id: String,
        name: String,
        mimeType: String,
        size: Int64? = nil,
        createdTime: Date? = nil,
        modifiedTime: Date? = nil,
        parents: [String]? = nil,
        trashed: Bool = false,
        trashedTime: Date? = nil,
        explicitlyTrashed: Bool = false,
        md5Checksum: String? = nil,
        version: String? = nil
    ) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.size = size
        self.createdTime = createdTime
        self.modifiedTime = modifiedTime
        self.parents = parents
        self.trashed = trashed
        self.trashedTime = trashedTime
        self.explicitlyTrashed = explicitlyTrashed
        self.md5Checksum = md5Checksum
        self.version = version
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, mimeType, size, createdTime, modifiedTime, parents, trashed, trashedTime
        case explicitlyTrashed, md5Checksum, version
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType) ?? ""
        size = try DriveInt64Coding.decode(from: container, forKey: .size)
        createdTime = try container.decodeIfPresent(String.self, forKey: .createdTime)
            .flatMap(DriveDateCoding.parse)
        modifiedTime = try container.decodeIfPresent(String.self, forKey: .modifiedTime)
            .flatMap(DriveDateCoding.parse)
        parents = try container.decodeIfPresent([String].self, forKey: .parents)
        trashed = try container.decodeIfPresent(Bool.self, forKey: .trashed) ?? false
        trashedTime = try container.decodeIfPresent(String.self, forKey: .trashedTime)
            .flatMap(DriveDateCoding.parse)
        explicitlyTrashed = try container.decodeIfPresent(Bool.self, forKey: .explicitlyTrashed) ?? false
        md5Checksum = try container.decodeIfPresent(String.self, forKey: .md5Checksum)
        version = try container.decodeIfPresent(String.self, forKey: .version)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(mimeType, forKey: .mimeType)
        try container.encodeIfPresent(size.map(String.init), forKey: .size)
        try container.encodeIfPresent(createdTime.map(DriveDateCoding.format), forKey: .createdTime)
        try container.encodeIfPresent(modifiedTime.map(DriveDateCoding.format), forKey: .modifiedTime)
        try container.encodeIfPresent(parents, forKey: .parents)
        try container.encode(trashed, forKey: .trashed)
        try container.encodeIfPresent(trashedTime.map(DriveDateCoding.format), forKey: .trashedTime)
        try container.encode(explicitlyTrashed, forKey: .explicitlyTrashed)
        try container.encodeIfPresent(md5Checksum, forKey: .md5Checksum)
        try container.encodeIfPresent(version, forKey: .version)
    }
}

/// `files.list` 응답입니다.
public struct DriveFileListResponse: Codable, Equatable, Sendable {
    public var files: [DriveFile]
    public var nextPageToken: String?
    public var incompleteSearch: Bool

    public init(files: [DriveFile] = [], nextPageToken: String? = nil, incompleteSearch: Bool = false) {
        self.files = files
        self.nextPageToken = nextPageToken
        self.incompleteSearch = incompleteSearch
    }

    private enum CodingKeys: String, CodingKey {
        case files, nextPageToken, incompleteSearch
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        files = try container.decodeIfPresent([DriveFile].self, forKey: .files) ?? []
        nextPageToken = try container.decodeIfPresent(String.self, forKey: .nextPageToken)
        incompleteSearch = try container.decodeIfPresent(Bool.self, forKey: .incompleteSearch) ?? false
    }
}

/// Changes API의 변경 항목 하나입니다.
public struct DriveChange: Codable, Equatable, Sendable {
    public var changeType: String?
    public var fileId: String?
    public var file: DriveFile?
    public var removed: Bool
    public var time: Date?

    public init(
        changeType: String? = nil,
        fileId: String? = nil,
        file: DriveFile? = nil,
        removed: Bool = false,
        time: Date? = nil
    ) {
        self.changeType = changeType
        self.fileId = fileId
        self.file = file
        self.removed = removed
        self.time = time
    }

    private enum CodingKeys: String, CodingKey {
        case changeType, fileId, file, removed, time
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        changeType = try container.decodeIfPresent(String.self, forKey: .changeType)
        fileId = try container.decodeIfPresent(String.self, forKey: .fileId)
        file = try container.decodeIfPresent(DriveFile.self, forKey: .file)
        removed = try container.decodeIfPresent(Bool.self, forKey: .removed) ?? false
        time = try container.decodeIfPresent(String.self, forKey: .time).flatMap(DriveDateCoding.parse)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(changeType, forKey: .changeType)
        try container.encodeIfPresent(fileId, forKey: .fileId)
        try container.encodeIfPresent(file, forKey: .file)
        try container.encode(removed, forKey: .removed)
        try container.encodeIfPresent(time.map(DriveDateCoding.format), forKey: .time)
    }
}

/// `changes.list` 응답입니다.
public struct DriveChangesResponse: Codable, Equatable, Sendable {
    public var changes: [DriveChange]
    public var nextPageToken: String?
    public var newStartPageToken: String?

    public init(changes: [DriveChange] = [], nextPageToken: String? = nil, newStartPageToken: String? = nil) {
        self.changes = changes
        self.nextPageToken = nextPageToken
        self.newStartPageToken = newStartPageToken
    }

    private enum CodingKeys: String, CodingKey {
        case changes, nextPageToken, newStartPageToken
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        changes = try container.decodeIfPresent([DriveChange].self, forKey: .changes) ?? []
        nextPageToken = try container.decodeIfPresent(String.self, forKey: .nextPageToken)
        newStartPageToken = try container.decodeIfPresent(String.self, forKey: .newStartPageToken)
    }
}

/// `changes.getStartPageToken` 응답입니다.
public struct DriveStartPageTokenResponse: Codable, Equatable, Sendable {
    public var startPageToken: String

    public init(startPageToken: String) {
        self.startPageToken = startPageToken
    }
}

/// Drive 저장 용량 정보입니다. 숫자는 API에서 문자열로 내려옵니다.
public struct DriveStorageQuota: Codable, Equatable, Sendable {
    public var limit: Int64?
    public var usage: Int64?
    public var usageInDrive: Int64?
    public var usageInDriveTrash: Int64?

    /// 남은 용량(바이트). 무제한이거나 알 수 없으면 `nil`입니다.
    public var remainingBytes: Int64? {
        guard let limit, let usage else { return nil }
        return max(0, limit - usage)
    }

    /// 사용 비율(0...1). 알 수 없으면 `nil`입니다.
    public var usedFraction: Double? {
        guard let limit, let usage, limit > 0 else { return nil }
        return min(1, max(0, Double(usage) / Double(limit)))
    }

    public init(limit: Int64? = nil, usage: Int64? = nil, usageInDrive: Int64? = nil, usageInDriveTrash: Int64? = nil) {
        self.limit = limit
        self.usage = usage
        self.usageInDrive = usageInDrive
        self.usageInDriveTrash = usageInDriveTrash
    }

    private enum CodingKeys: String, CodingKey {
        case limit, usage, usageInDrive, usageInDriveTrash
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        limit = try DriveInt64Coding.decode(from: container, forKey: .limit)
        usage = try DriveInt64Coding.decode(from: container, forKey: .usage)
        usageInDrive = try DriveInt64Coding.decode(from: container, forKey: .usageInDrive)
        usageInDriveTrash = try DriveInt64Coding.decode(from: container, forKey: .usageInDriveTrash)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(limit.map(String.init), forKey: .limit)
        try container.encodeIfPresent(usage.map(String.init), forKey: .usage)
        try container.encodeIfPresent(usageInDrive.map(String.init), forKey: .usageInDrive)
        try container.encodeIfPresent(usageInDriveTrash.map(String.init), forKey: .usageInDriveTrash)
    }
}

/// Drive 사용자 정보입니다.
public struct DriveUser: Codable, Equatable, Sendable {
    public var displayName: String?
    public var emailAddress: String?
    public var permissionId: String?

    public init(displayName: String? = nil, emailAddress: String? = nil, permissionId: String? = nil) {
        self.displayName = displayName
        self.emailAddress = emailAddress
        self.permissionId = permissionId
    }
}

/// `about.get` 응답입니다.
public struct DriveAbout: Codable, Equatable, Sendable {
    public var storageQuota: DriveStorageQuota?
    public var user: DriveUser?
    public var maxUploadSize: Int64?

    public init(storageQuota: DriveStorageQuota? = nil, user: DriveUser? = nil, maxUploadSize: Int64? = nil) {
        self.storageQuota = storageQuota
        self.user = user
        self.maxUploadSize = maxUploadSize
    }

    private enum CodingKeys: String, CodingKey {
        case storageQuota, user, maxUploadSize
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        storageQuota = try container.decodeIfPresent(DriveStorageQuota.self, forKey: .storageQuota)
        user = try container.decodeIfPresent(DriveUser.self, forKey: .user)
        maxUploadSize = try DriveInt64Coding.decode(from: container, forKey: .maxUploadSize)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(storageQuota, forKey: .storageQuota)
        try container.encodeIfPresent(user, forKey: .user)
        try container.encodeIfPresent(maxUploadSize.map(String.init), forKey: .maxUploadSize)
    }
}
