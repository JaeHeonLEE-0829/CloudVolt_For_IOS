import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// OAuth 토큰 공급은 Apple 어댑터가 구현하고, 코어는 이 프로토콜만 의존합니다.
public protocol DriveAccessTokenProviding: Sendable {
    func accessToken() async throws -> String
}

/// 멱등한 읽기 요청(GET)의 자동 재시도 정책입니다.
///
/// 폴더가 수백 개인 보관함은 목록 조회 요청이 수백 번 나가므로, 요청
/// 하나가 일시적으로 실패해도 전체 불러오기가 처음부터 다시 시작하지
/// 않도록 지수 백오프로 재시도합니다. 쓰기 요청은 중복 생성 위험이 있어
/// 재시도하지 않습니다.
public struct DriveRetryPolicy: Equatable, Sendable {
    /// 첫 시도까지 포함한 최대 시도 횟수입니다.
    public var maxAttempts: Int
    /// 첫 재시도 전 대기 시간(초)입니다. 이후 두 배씩 늘어납니다.
    public var baseDelaySeconds: TimeInterval
    /// 대기 시간 상한(초)입니다. 서버 `Retry-After`도 이 값으로 자릅니다.
    public var maxDelaySeconds: TimeInterval

    public init(
        maxAttempts: Int = 3,
        baseDelaySeconds: TimeInterval = 0.5,
        maxDelaySeconds: TimeInterval = 30
    ) {
        self.maxAttempts = max(1, maxAttempts)
        self.baseDelaySeconds = max(0, baseDelaySeconds)
        self.maxDelaySeconds = max(0, maxDelaySeconds)
    }

    /// `attempt`(1부터 시작하는 실패한 시도 번호) 뒤 대기 시간입니다.
    func delay(afterAttempt attempt: Int, error: DriveError) -> TimeInterval {
        let backoff = baseDelaySeconds * pow(2, Double(max(0, attempt - 1)))
        return min(maxDelaySeconds, max(backoff, error.retryAfter ?? 0))
    }
}

public struct DriveClientConfiguration: Equatable, Sendable {
    public let baseURL: URL
    public let uploadBaseURL: URL
    public let vaultFolderName: String
    public let retryPolicy: DriveRetryPolicy

    public init(
        baseURL: URL = URL(string: "https://www.googleapis.com/drive/v3/")!,
        uploadBaseURL: URL = URL(string: "https://www.googleapis.com/upload/drive/v3/")!,
        vaultFolderName: String = "vault",
        retryPolicy: DriveRetryPolicy = DriveRetryPolicy()
    ) {
        self.baseURL = baseURL
        self.uploadBaseURL = uploadBaseURL
        self.vaultFolderName = vaultFolderName
        self.retryPolicy = retryPolicy
    }
}

/// `files.list` 조회 조건입니다. `q` 문자열은 이스케이프해 조립합니다.
public struct DriveListOptions: Equatable, Sendable {
    public static let defaultFields =
        "nextPageToken,incompleteSearch,files(id,name,mimeType,size,createdTime,modifiedTime,"
            + "parents,trashed,trashedTime,explicitlyTrashed,md5Checksum,version)"

    public var parentID: String?
    public var nameEquals: String?
    public var nameContains: String?
    public var mimeType: String?
    public var trashed: Bool?
    /// 이미 조립된 추가 `q` 절입니다. 다른 조건과 `and`로 연결됩니다.
    public var additionalQuery: String?
    public var pageSize: Int
    public var pageToken: String?
    public var orderBy: String?
    public var fields: String
    public var spaces: String

    public init(
        parentID: String? = nil,
        nameEquals: String? = nil,
        nameContains: String? = nil,
        mimeType: String? = nil,
        trashed: Bool? = nil,
        additionalQuery: String? = nil,
        pageSize: Int = 1_000,
        pageToken: String? = nil,
        orderBy: String? = "folder,name",
        fields: String = DriveListOptions.defaultFields,
        spaces: String = "drive"
    ) {
        self.parentID = parentID
        self.nameEquals = nameEquals
        self.nameContains = nameContains
        self.mimeType = mimeType
        self.trashed = trashed
        self.additionalQuery = additionalQuery
        self.pageSize = pageSize
        self.pageToken = pageToken
        self.orderBy = orderBy
        self.fields = fields
        self.spaces = spaces
    }

    /// Drive `q` 파라미터 값입니다. 조건이 없으면 `nil`입니다.
    public var query: String? {
        var clauses: [String] = []
        if let parentID {
            clauses.append("'\(Self.escapeQueryValue(parentID))' in parents")
        }
        if let nameEquals {
            clauses.append("name = '\(Self.escapeQueryValue(nameEquals))'")
        }
        if let nameContains {
            clauses.append("name contains '\(Self.escapeQueryValue(nameContains))'")
        }
        if let mimeType {
            clauses.append("mimeType = '\(Self.escapeQueryValue(mimeType))'")
        }
        if let trashed {
            clauses.append("trashed = \(trashed)")
        }
        if let additionalQuery, !additionalQuery.isEmpty {
            clauses.append(additionalQuery)
        }
        return clauses.isEmpty ? nil : clauses.joined(separator: " and ")
    }

    /// Drive 쿼리 문자열 리터럴용 이스케이프입니다. 역슬래시와 작은따옴표를 이스케이프합니다.
    public static func escapeQueryValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }
}

/// Range 다운로드 결과입니다.
public struct DriveDownloadChunk: Equatable, Sendable {
    public var data: Data
    /// 서버가 돌려준 `Content-Range` 헤더 원문입니다.
    public var contentRange: String?
    /// 전체 파일 크기(바이트). 알 수 없으면 `nil`입니다.
    public var totalSize: Int64?

    public init(data: Data, contentRange: String? = nil, totalSize: Int64? = nil) {
        self.data = data
        self.contentRange = contentRange
        self.totalSize = totalSize
    }
}

/// Google Drive REST API v3 클라이언트입니다.
///
/// 토큰 공급과 HTTP 전송을 주입받아 Linux에서도 Mock으로 테스트할 수 있습니다.
/// 오류는 `DriveError`로 분류되며 토큰·파일 ID·응답 본문을 노출하지 않습니다.
public struct DriveClient: Sendable {
    public static let fileFields =
        "id,name,mimeType,size,createdTime,modifiedTime,parents,trashed,trashedTime,"
            + "explicitlyTrashed,md5Checksum,version"

    public let configuration: DriveClientConfiguration
    let tokenProvider: any DriveAccessTokenProviding
    let transport: any DriveHTTPTransport
    /// 재시도 대기 실행기입니다. 테스트에서는 기록용으로 교체합니다.
    let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        configuration: DriveClientConfiguration = DriveClientConfiguration(),
        tokenProvider: any DriveAccessTokenProviding,
        transport: any DriveHTTPTransport = URLSessionDriveHTTPTransport(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        self.configuration = configuration
        self.tokenProvider = tokenProvider
        self.transport = transport
        self.sleep = sleep
    }

    // MARK: - 목록/메타데이터

    public func listFiles(options: DriveListOptions = DriveListOptions()) async throws -> DriveFileListResponse {
        var queryItems = [
            URLQueryItem(name: "fields", value: options.fields),
            URLQueryItem(name: "pageSize", value: String(min(1_000, max(1, options.pageSize)))),
            URLQueryItem(name: "spaces", value: options.spaces),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
            URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
        ]
        if let query = options.query {
            queryItems.append(URLQueryItem(name: "q", value: query))
        }
        if let orderBy = options.orderBy {
            queryItems.append(URLQueryItem(name: "orderBy", value: orderBy))
        }
        if let pageToken = options.pageToken {
            queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        let response = try await perform(method: "GET", url: makeURL(path: "files", queryItems: queryItems))
        return try decode(DriveFileListResponse.self, from: response.body)
    }

    /// 페이지네이션을 끝까지 따라가 전체 목록을 모읍니다.
    public func listAllFiles(options: DriveListOptions = DriveListOptions()) async throws -> [DriveFile] {
        var options = options
        var files: [DriveFile] = []
        var seenTokens: Set<String> = []
        while true {
            let page = try await listFiles(options: options)
            files.append(contentsOf: page.files)
            guard let next = page.nextPageToken, !next.isEmpty, !seenTokens.contains(next) else {
                return files
            }
            seenTokens.insert(next)
            options.pageToken = next
        }
    }

    public func fileMetadata(id: String, fields: String = DriveClient.fileFields) async throws -> DriveFile {
        let url = makeURL(
            path: "files/\(Self.encodePathSegment(id))",
            queryItems: [
                URLQueryItem(name: "fields", value: fields),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
            ]
        )
        let response = try await perform(method: "GET", url: url)
        return try decode(DriveFile.self, from: response.body)
    }

    /// 보관함 원본 폴더가 비어 있는지 Drive 원본 자식을 직접 조회해 판정합니다.
    ///
    /// crypt 복호화를 거치지 않으므로, 이름이 암호화돼 복호화할 수 없는 자식이
    /// 있어도 비어 있지 않다고 판정합니다. 휴지통에 있는 자식도 존재로 셉니다.
    public func vaultIsEmpty(rawVaultFolderID: String) async throws -> Bool {
        let options = DriveListOptions(
            parentID: rawVaultFolderID,
            pageSize: 1,
            orderBy: nil,
            fields: "files(id)"
        )
        let response = try await listFiles(options: options)
        return response.files.isEmpty
    }
}

public extension DriveClient {
    // MARK: - 다운로드

    /// 파일 내용을 내려받습니다. `range`를 주면 HTTP Range 요청을 보냅니다.
    func download(fileID: String, range: ClosedRange<Int64>? = nil) async throws -> Data {
        try await downloadChunk(fileID: fileID, range: range).data
    }

    /// 오프셋/길이로 파일 일부를 내려받습니다.
    func download(fileID: String, offset: Int64, length: Int64) async throws -> Data {
        guard offset >= 0, length > 0 else {
            throw DriveError.invalidRequest
        }
        return try await download(fileID: fileID, range: offset ... (offset + length - 1))
    }

    func downloadChunk(fileID: String, range: ClosedRange<Int64>? = nil) async throws -> DriveDownloadChunk {
        if let range, range.lowerBound < 0 {
            throw DriveError.invalidRequest
        }
        let url = makeURL(
            path: "files/\(Self.encodePathSegment(fileID))",
            queryItems: [
                URLQueryItem(name: "alt", value: "media"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
            ]
        )
        var headers: [String: String] = [:]
        if let range {
            headers["Range"] = "bytes=\(range.lowerBound)-\(range.upperBound)"
        }
        let response = try await perform(method: "GET", url: url, headers: headers, allowedStatusCodes: [200, 206])
        let contentRange = response.header(forField: "Content-Range")
        return DriveDownloadChunk(
            data: response.body,
            contentRange: contentRange,
            totalSize: Self.totalSize(fromContentRange: contentRange)
        )
    }

    // MARK: - 생성/이동/이름변경/휴지통

    func createFolder(name: String, parentID: String? = nil) async throws -> DriveFile {
        var metadata: [String: Any] = ["name": name, "mimeType": DriveFile.folderMimeType]
        if let parentID {
            metadata["parents"] = [parentID]
        }
        let url = makeURL(
            path: "files",
            queryItems: [
                URLQueryItem(name: "fields", value: Self.fileFields),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
            ]
        )
        let response = try await perform(method: "POST", url: url, jsonBody: metadata)
        return try decode(DriveFile.self, from: response.body)
    }

    /// 이름 변경과 부모 이동을 한 번의 메타데이터 갱신으로 수행합니다.
    func updateMetadata(
        fileID: String,
        name: String? = nil,
        addParents: [String] = [],
        removeParents: [String] = []
    ) async throws -> DriveFile {
        var queryItems = [
            URLQueryItem(name: "fields", value: Self.fileFields),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
        ]
        if !addParents.isEmpty {
            queryItems.append(URLQueryItem(name: "addParents", value: addParents.joined(separator: ",")))
        }
        if !removeParents.isEmpty {
            queryItems.append(URLQueryItem(name: "removeParents", value: removeParents.joined(separator: ",")))
        }
        var metadata: [String: Any] = [:]
        if let name {
            metadata["name"] = name
        }
        let url = makeURL(path: "files/\(Self.encodePathSegment(fileID))", queryItems: queryItems)
        let response = try await perform(method: "PATCH", url: url, jsonBody: metadata)
        return try decode(DriveFile.self, from: response.body)
    }

    func rename(fileID: String, name: String) async throws -> DriveFile {
        try await updateMetadata(fileID: fileID, name: name)
    }

    /// 파일을 서버에서 복사합니다(`files.copy`).
    ///
    /// 암호화된 보관함 파일은 내용을 내려받지 않고 암호문 그대로
    /// 복제되므로, 복호화·재암호화 없이 복사할 수 있습니다.
    /// 폴더 복사는 Drive가 지원하지 않아 호출자가 재귀 처리합니다.
    func copyFile(
        fileID: String,
        name: String? = nil,
        parentID: String? = nil
    ) async throws -> DriveFile {
        var metadata: [String: Any] = [:]
        if let name {
            metadata["name"] = name
        }
        if let parentID {
            metadata["parents"] = [parentID]
        }
        let url = makeURL(
            path: "files/\(Self.encodePathSegment(fileID))/copy",
            queryItems: [
                URLQueryItem(name: "fields", value: Self.fileFields),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
            ]
        )
        let response = try await perform(method: "POST", url: url, jsonBody: metadata)
        return try decode(DriveFile.self, from: response.body)
    }

    func move(fileID: String, addParents: [String], removeParents: [String]) async throws -> DriveFile {
        try await updateMetadata(fileID: fileID, addParents: addParents, removeParents: removeParents)
    }

    func trash(fileID: String) async throws -> DriveFile {
        try await setTrashed(fileID: fileID, trashed: true)
    }

    func restoreFromTrash(fileID: String) async throws -> DriveFile {
        try await setTrashed(fileID: fileID, trashed: false)
    }

    /// 휴지통 항목 전체를 페이지네이션으로 모읍니다.
    ///
    /// Drive `files.list`의 `orderBy` 유효 키에 `trashedTime`이 없어
    /// (보내면 400) 정렬 키를 보내지 않습니다. 삭제 시각 정렬은
    /// 호출자(`VaultTrashEngine`)가 합니다. 이 목록은 계정 전체
    /// 휴지통이므로, 보관함 범위로 좁히는 일도 호출자 책임입니다.
    /// 계정 전체 휴지통을 비우는 API는 의도적으로 제공하지 않습니다.
    func listTrashedFiles(pageSize: Int = 1_000) async throws -> [DriveFile] {
        try await listAllFiles(
            options: DriveListOptions(
                trashed: true,
                pageSize: pageSize,
                orderBy: nil
            )
        )
    }

    func deletePermanently(fileID: String) async throws {
        let url = makeURL(
            path: "files/\(Self.encodePathSegment(fileID))",
            queryItems: [URLQueryItem(name: "supportsAllDrives", value: "true")]
        )
        _ = try await perform(method: "DELETE", url: url, allowedStatusCodes: [200, 204])
    }

    private func setTrashed(fileID: String, trashed: Bool) async throws -> DriveFile {
        let url = makeURL(
            path: "files/\(Self.encodePathSegment(fileID))",
            queryItems: [
                URLQueryItem(name: "fields", value: Self.fileFields),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
            ]
        )
        let response = try await perform(method: "PATCH", url: url, jsonBody: ["trashed": trashed])
        return try decode(DriveFile.self, from: response.body)
    }
}

extension DriveClient {
    // MARK: - Changes / About

    public func changesStartPageToken() async throws -> String {
        let url = makeURL(
            path: "changes/startPageToken",
            queryItems: [URLQueryItem(name: "supportsAllDrives", value: "true")]
        )
        let response = try await perform(method: "GET", url: url)
        return try decode(DriveStartPageTokenResponse.self, from: response.body).startPageToken
    }

    public func listChanges(
        pageToken: String,
        pageSize: Int = 1_000,
        includeRemoved: Bool = true,
        fields: String = "nextPageToken,newStartPageToken,changes(changeType,fileId,removed,time,file(\(DriveClient.fileFields)))"
    ) async throws -> DriveChangesResponse {
        let url = makeURL(
            path: "changes",
            queryItems: [
                URLQueryItem(name: "pageToken", value: pageToken),
                URLQueryItem(name: "pageSize", value: String(min(1_000, max(1, pageSize)))),
                URLQueryItem(name: "includeRemoved", value: String(includeRemoved)),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
                URLQueryItem(name: "fields", value: fields),
            ]
        )
        let response = try await perform(method: "GET", url: url)
        return try decode(DriveChangesResponse.self, from: response.body)
    }

    public func about(
        fields: String = "storageQuota(limit,usage,usageInDrive,usageInDriveTrash),"
            + "user(displayName,emailAddress,permissionId),maxUploadSize"
    ) async throws -> DriveAbout {
        let url = makeURL(path: "about", queryItems: [URLQueryItem(name: "fields", value: fields)])
        let response = try await perform(method: "GET", url: url)
        return try decode(DriveAbout.self, from: response.body)
    }

    // MARK: - 내부 도우미

    func makeURL(path: String, queryItems: [URLQueryItem] = [], upload: Bool = false) -> URL {
        let base = upload ? configuration.uploadBaseURL : configuration.baseURL
        var baseString = base.absoluteString
        if !baseString.hasSuffix("/") {
            baseString += "/"
        }
        var components = URLComponents(string: baseString + path)
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }
        return components?.url ?? base
    }

    /// 인증 헤더를 붙여 요청하고, 허용 상태 코드가 아니면 `DriveError`로 분류합니다.
    ///
    /// GET 같은 멱등한 읽기 요청은 재시도 가능한 오류(속도 제한·서버
    /// 오류·전송 끊김)에 한해 `retryPolicy`만큼 백오프 후 다시 보냅니다.
    /// 쓰기 요청은 서버에 이미 닿았을 수 있어 자동 재시도하지 않습니다.
    @discardableResult
    func perform(
        method: String,
        url: URL,
        headers: [String: String] = [:],
        body: Data? = nil,
        allowedStatusCodes: Set<Int> = [200, 201]
    ) async throws -> DriveHTTPResponse {
        let policy = configuration.retryPolicy
        let maxAttempts = method == "GET" ? policy.maxAttempts : 1
        var attempt = 0
        while true {
            attempt += 1
            do {
                return try await performOnce(
                    method: method,
                    url: url,
                    headers: headers,
                    body: body,
                    allowedStatusCodes: allowedStatusCodes
                )
            } catch let error as DriveError {
                guard error.isRetryable, attempt < maxAttempts else {
                    throw error
                }
                try await sleep(policy.delay(afterAttempt: attempt, error: error))
            }
        }
    }

    private func performOnce(
        method: String,
        url: URL,
        headers: [String: String],
        body: Data?,
        allowedStatusCodes: Set<Int>
    ) async throws -> DriveHTTPResponse {
        let token = try await tokenProvider.accessToken()
        var allHeaders = headers
        allHeaders["Authorization"] = "Bearer \(token)"
        if allHeaders["Accept"] == nil {
            allHeaders["Accept"] = "application/json"
        }
        let request = DriveHTTPRequest(method: method, url: url, headers: allHeaders, body: body)
        let response: DriveHTTPResponse
        do {
            response = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as DriveError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            // 전송 오류 원문에는 주소 등이 섞일 수 있어 분류만 노출합니다.
            throw DriveError.classify(transportError: error)
        }
        guard allowedStatusCodes.contains(response.statusCode) else {
            throw DriveError.classify(response: response)
        }
        return response
    }

    @discardableResult
    func perform(
        method: String,
        url: URL,
        jsonBody: [String: Any],
        allowedStatusCodes: Set<Int> = [200, 201]
    ) async throws -> DriveHTTPResponse {
        let body: Data
        do {
            body = try JSONSerialization.data(withJSONObject: jsonBody)
        } catch {
            throw DriveError.invalidRequest
        }
        return try await perform(
            method: method,
            url: url,
            headers: ["Content-Type": "application/json; charset=UTF-8"],
            body: body,
            allowedStatusCodes: allowedStatusCodes
        )
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw DriveError.decodingFailed
        }
    }

    static func encodePathSegment(_ segment: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    static func totalSize(fromContentRange contentRange: String?) -> Int64? {
        guard let contentRange, let slash = contentRange.lastIndex(of: "/") else {
            return nil
        }
        return Int64(contentRange[contentRange.index(after: slash)...])
    }
}

/// Drive REST 요청 조립 경계입니다. 실제 목록, 전송, 휴지통 API는 M2 이후에 추가합니다.
public struct DriveRequestBuilder: Sendable {
    public let configuration: DriveClientConfiguration

    public init(configuration: DriveClientConfiguration = DriveClientConfiguration()) {
        self.configuration = configuration
    }

    public func makeListFilesRequest(pageToken: String? = nil) -> URLRequest {
        var components = URLComponents(
            url: configuration.baseURL.appendingPathComponent("files"),
            resolvingAgainstBaseURL: false
        )
        let fields = "nextPageToken,files(id,name,mimeType,size,modifiedTime,parents,trashed)"
        var queryItems = [
            URLQueryItem(name: "fields", value: fields),
            URLQueryItem(name: "pageSize", value: "1000"),
        ]
        if let pageToken {
            queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        components?.queryItems = queryItems
        var request = URLRequest(url: components?.url ?? configuration.baseURL)
        request.httpMethod = "GET"
        return request
    }
}
