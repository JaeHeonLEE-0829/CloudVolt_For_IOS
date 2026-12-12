import DriveClient
import Foundation
import XCTest
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class DriveClientTests: XCTestCase {
    func testDefaultConfigurationUsesVaultFolder() {
        let configuration = DriveClientConfiguration()
        XCTAssertEqual(configuration.vaultFolderName, "vault")
        XCTAssertEqual(configuration.baseURL.absoluteString, "https://www.googleapis.com/drive/v3/")
    }

    func testListFilesRequestDoesNotEmbedCredentials() {
        let request = DriveRequestBuilder().makeListFilesRequest()
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertTrue(request.url?.absoluteString.contains("/drive/v3/files") == true)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }
}
