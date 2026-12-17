import Foundation

public extension DriveClient {
    // MARK: - 다운로드

    /// 파일 내용을 내려받습니다. `range`를 주면 HTTP Range 요청을 보냅니다.
    func download(fileID: String, range: ClosedRange<Int64>? = nil) async throws -> Data {
        try await downloadChunk(fileID: fileID, range: range).data
    }

    /// 파일 전체를 요청 하나로 내려받습니다. 호출한 작업이 취소되면 바로 멈춥니다.
    func downloadWhole(fileID: String) async throws -> Data {
        try await perform(
            method: "GET",
            url: mediaURL(fileID: fileID),
            stopsWhenCancelled: true
        ).body
    }

    private func mediaURL(fileID: String) -> URL {
        makeURL(
            path: "files/\(Self.encodePathSegment(fileID))",
            queryItems: [
                URLQueryItem(name: "alt", value: "media"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
            ]
        )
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
        let url = mediaURL(fileID: fileID)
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
}
