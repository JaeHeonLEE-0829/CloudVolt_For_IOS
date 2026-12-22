import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Resumable 업로드 세션입니다. 세션 주소 자체가 자격 증명 역할을 하므로 로그에 남기지 마세요.
public struct DriveResumableUploadSession: Codable, Equatable, Sendable {
    public var uploadURL: URL
    public var totalSize: Int64
    public var mimeType: String

    public init(uploadURL: URL, totalSize: Int64, mimeType: String) {
        self.uploadURL = uploadURL
        self.totalSize = totalSize
        self.mimeType = mimeType
    }
}

/// 청크 전송/상태 조회 결과입니다.
public enum DriveUploadChunkResult: Equatable, Sendable {
    /// 308 응답. 서버가 `receivedBytes`까지 받았으니 그 지점부터 이어 보내면 됩니다.
    case incomplete(receivedBytes: Int64)
    /// 업로드 완료. 생성/갱신된 파일 메타데이터입니다.
    case completed(DriveFile)
}

public extension DriveClient {
    /// Google이 요구하는 청크 크기 단위(256KiB)입니다. 마지막 청크만 예외입니다.
    static var resumableChunkUnit: Int {
        256 * 1_024
    }

    /// Resumable 업로드 세션을 시작합니다. `existingFileID`를 주면 기존 파일을 교체합니다.
    func beginResumableUpload(
        name: String,
        parentID: String? = nil,
        mimeType: String = "application/octet-stream",
        totalSize: Int64,
        existingFileID: String? = nil
    ) async throws -> DriveResumableUploadSession {
        guard totalSize >= 0 else {
            throw DriveError.invalidRequest
        }
        var metadata: [String: Any] = ["name": name, "mimeType": mimeType]
        if let parentID, existingFileID == nil {
            metadata["parents"] = [parentID]
        }
        let path = existingFileID.map { "files/\(Self.encodePathSegment($0))" } ?? "files"
        let url = makeURL(
            path: path,
            queryItems: [
                URLQueryItem(name: "uploadType", value: "resumable"),
                URLQueryItem(name: "fields", value: Self.fileFields),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
            ],
            upload: true
        )
        let body: Data
        do {
            body = try JSONSerialization.data(withJSONObject: metadata)
        } catch {
            throw DriveError.invalidRequest
        }
        let response = try await perform(
            method: existingFileID == nil ? "POST" : "PATCH",
            url: url,
            headers: [
                "Content-Type": "application/json; charset=UTF-8",
                "X-Upload-Content-Type": mimeType,
                "X-Upload-Content-Length": String(totalSize),
            ],
            body: body
        )
        guard let location = response.header(forField: "Location"),
              let uploadURL = URL(string: location)
        else {
            throw DriveError.invalidResponse
        }
        return DriveResumableUploadSession(uploadURL: uploadURL, totalSize: totalSize, mimeType: mimeType)
    }

    /// 청크 하나를 전송합니다. `offset`은 이 청크가 시작되는 바이트 위치입니다.
    func uploadChunk(
        session: DriveResumableUploadSession,
        data: Data,
        offset: Int64
    ) async throws -> DriveUploadChunkResult {
        guard offset >= 0, offset + Int64(data.count) <= session.totalSize else {
            throw DriveError.invalidRequest
        }
        let contentRange = if data.isEmpty {
            // 0바이트 파일의 최종 청크입니다.
            "bytes */\(session.totalSize)"
        } else {
            "bytes \(offset)-\(offset + Int64(data.count) - 1)/\(session.totalSize)"
        }
        return try await sendUploadRequest(session: session, data: data, contentRange: contentRange)
    }

    /// 세션 상태를 조회해 서버가 받은 바이트 수를 확인합니다(재개 지점 판정).
    func queryUploadStatus(session: DriveResumableUploadSession) async throws -> DriveUploadChunkResult {
        try await sendUploadRequest(
            session: session,
            data: Data(),
            contentRange: "bytes */\(session.totalSize)"
        )
    }

    /// 데이터 전체를 Resumable 업로드로 올리는 편의 메서드입니다.
    ///
    /// 308 응답으로 서버가 덜 받았다고 알려 주면 받은 지점부터 다시 보냅니다.
    /// `chunkSize`는 256KiB 단위로 올림해 맞춥니다.
    func uploadResumable(
        name: String,
        parentID: String? = nil,
        mimeType: String = "application/octet-stream",
        data: Data,
        chunkSize: Int = 8 * 1_024 * 1_024,
        existingFileID: String? = nil
    ) async throws -> DriveFile {
        let session = try await beginResumableUpload(
            name: name,
            parentID: parentID,
            mimeType: mimeType,
            totalSize: Int64(data.count),
            existingFileID: existingFileID
        )
        let unit = Self.resumableChunkUnit
        let effectiveChunkSize = max(unit, (max(1, chunkSize) + unit - 1) / unit * unit)

        var offset = 0
        var attempts = 0
        while true {
            attempts += 1
            guard attempts <= 10_000 else {
                throw DriveError.invalidResponse
            }
            let end = min(data.count, offset + effectiveChunkSize)
            let chunk = data.subdata(in: offset ..< end)
            switch try await uploadChunk(session: session, data: chunk, offset: Int64(offset)) {
            case let .completed(file):
                return file
            case let .incomplete(receivedBytes):
                let received = Int(receivedBytes)
                if received >= data.count {
                    // 전부 받았는데 완료 응답이 없으면 상태를 조회해 확정합니다.
                    switch try await queryUploadStatus(session: session) {
                    case let .completed(file):
                        return file
                    case .incomplete:
                        throw DriveError.invalidResponse
                    }
                }
                // 진전이 없어도 서버가 알려 준 지점부터 다시 보냅니다.
                offset = max(0, received)
            }
        }
    }

    private func sendUploadRequest(
        session: DriveResumableUploadSession,
        data: Data,
        contentRange: String
    ) async throws -> DriveUploadChunkResult {
        let response = try await perform(
            method: "PUT",
            url: session.uploadURL,
            headers: [
                "Content-Type": session.mimeType,
                "Content-Length": String(data.count),
                "Content-Range": contentRange,
            ],
            body: data,
            allowedStatusCodes: [200, 201, 308]
        )
        if response.statusCode == 308 {
            return .incomplete(receivedBytes: Self.receivedBytes(fromRangeHeader: response.header(forField: "Range")))
        }
        return try .completed(decode(DriveFile.self, from: response.body))
    }

    /// 308 응답의 `Range: bytes=0-N`에서 받은 바이트 수(N+1)를 구합니다.
    internal static func receivedBytes(fromRangeHeader range: String?) -> Int64 {
        guard let range else {
            return 0
        }
        // 형식: bytes=0-1023
        let value = range.hasPrefix("bytes=") ? String(range.dropFirst("bytes=".count)) : range
        guard let dash = value.lastIndex(of: "-"),
              let lastByte = Int64(value[value.index(after: dash)...])
        else {
            return 0
        }
        return lastByte + 1
    }
}
