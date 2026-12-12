import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// OAuth 토큰 공급은 Apple 어댑터가 구현하고, 코어는 이 프로토콜만 의존합니다.
public protocol DriveAccessTokenProviding: Sendable {
    func accessToken() async throws -> String
}

public struct DriveClientConfiguration: Equatable, Sendable {
    public let baseURL: URL
    public let vaultFolderName: String

    public init(
        baseURL: URL = URL(string: "https://www.googleapis.com/drive/v3/")!,
        vaultFolderName: String = "vault"
    ) {
        self.baseURL = baseURL
        self.vaultFolderName = vaultFolderName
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
