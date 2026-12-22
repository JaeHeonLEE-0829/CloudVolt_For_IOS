import DriveClient
import Foundation
import VaultAppleAdapters
import VaultCore
import VaultCrypto
import XCTest

/// 테스트용 인메모리 비밀 저장소입니다.
actor InMemorySecretStore: SecretStoring {
    private var values: [String: String] = [:]

    func secret(forKey key: String) async throws -> String? {
        values[key]
    }

    func setSecret(_ secret: String?, forKey key: String) async throws {
        values[key] = secret
    }
}

final class KeychainOAuthTokenStoreTests: XCTestCase {
    func testSaveAndAccessToken() async throws {
        let store = KeychainOAuthTokenStore(secretStore: InMemorySecretStore())
        let tokenSet = OAuthTokenSet(
            accessToken: "access-1",
            refreshToken: "refresh-1",
            expiresAt: Date().addingTimeInterval(3_600),
            scope: GoogleOAuthConfiguration.driveScope
        )
        try await store.save(tokenSet)
        let accessToken = try await store.accessToken()
        XCTAssertEqual(accessToken, "access-1")
        let stored = try await store.storedTokenSet()
        XCTAssertEqual(stored, tokenSet)
    }

    func testNoStoredTokenThrows() async {
        let store = KeychainOAuthTokenStore(secretStore: InMemorySecretStore())
        do {
            _ = try await store.accessToken()
            XCTFail("noStoredToken 오류가 필요합니다")
        } catch {
            XCTAssertEqual(error as? GoogleOAuthError, .noStoredToken)
        }
    }

    func testExpiredTokenRefreshesAndSaves() async throws {
        let secretStore = InMemorySecretStore()
        let now = Date(timeIntervalSince1970: 3_000_000)
        let store = KeychainOAuthTokenStore(
            secretStore: secretStore,
            refreshHandler: { current in
                OAuthTokenSet(
                    accessToken: "access-2",
                    refreshToken: current.refreshToken,
                    expiresAt: now.addingTimeInterval(3_600),
                    scope: current.scope
                )
            },
            now: { now }
        )
        try await store.save(
            OAuthTokenSet(
                accessToken: "access-1",
                refreshToken: "refresh-1",
                expiresAt: now.addingTimeInterval(30),
                scope: nil
            )
        )
        // 만료 30초 전이라 leeway(120초) 안이라 갱신돼야 합니다.
        let accessToken = try await store.accessToken()
        XCTAssertEqual(accessToken, "access-2")
        let stored = try await store.storedTokenSet()
        XCTAssertEqual(stored?.accessToken, "access-2")
        XCTAssertEqual(stored?.refreshToken, "refresh-1")
    }

    func testRefreshFailuresBecomeDriveErrors() async throws {
        let cases: [(GoogleOAuthError, DriveError)] = [
            (.networkFailed(URLError.Code.notConnectedToInternet.rawValue), .networkUnavailable),
            (.networkFailed(URLError.Code.timedOut.rawValue), .connectionInterrupted),
            (.tokenRequestFailed(statusCode: 503, errorCode: nil), .serverError(statusCode: 503, retryAfterSeconds: nil)),
            (.tokenRequestFailed(statusCode: 400, errorCode: "invalid_grant"), .unauthorized),
        ]
        for (failure, expected) in cases {
            let store = KeychainOAuthTokenStore(
                secretStore: InMemorySecretStore(),
                refreshHandler: { _ in throw failure }
            )
            try await store.save(
                OAuthTokenSet(accessToken: "access-1", refreshToken: "refresh-1", expiresAt: .distantPast, scope: nil)
            )
            do {
                _ = try await store.accessToken()
                XCTFail("갱신에 실패하면 오류가 필요합니다")
            } catch {
                XCTAssertEqual(error as? DriveError, expected)
            }
        }
    }

    func testClearRemovesToken() async throws {
        let store = KeychainOAuthTokenStore(secretStore: InMemorySecretStore())
        try await store.save(
            OAuthTokenSet(
                accessToken: "access-1",
                refreshToken: nil,
                expiresAt: Date().addingTimeInterval(3_600),
                scope: nil
            )
        )
        try await store.clear()
        let stored = try await store.storedTokenSet()
        XCTAssertNil(stored)
    }

    func testTokenSetCodableRoundTrip() throws {
        let tokenSet = OAuthTokenSet(
            accessToken: "access-1",
            refreshToken: "refresh-1",
            expiresAt: Date(timeIntervalSince1970: 1_234_567.25),
            scope: GoogleOAuthConfiguration.driveScope
        )
        let data = try JSONEncoder().encode(tokenSet)
        let decoded = try JSONDecoder().decode(OAuthTokenSet.self, from: data)
        XCTAssertEqual(decoded, tokenSet)
    }
}

final class RecoveryKitAdapterTests: XCTestCase {
    private func makeKit() -> RecoveryKit {
        RecoveryKit(password: "dummy-password-1234", password2: "dummy-salt-123456")
    }

    func testFileNameIsNFC() {
        XCTAssertEqual(RecoveryKitAdapter.fileName, "CloudVault-복구키트.txt")
        XCTAssertEqual(
            RecoveryKitAdapter.fileName,
            RecoveryKitAdapter.fileName.precomposedStringWithCanonicalMapping
        )
    }

    func testTextAndDataRoundTrip() throws {
        let kit = makeKit()
        XCTAssertEqual(try RecoveryKitAdapter.kit(fromText: RecoveryKitAdapter.text(for: kit)), kit)
        XCTAssertEqual(try RecoveryKitAdapter.kit(fromData: RecoveryKitAdapter.data(for: kit)), kit)
    }

    func testDataUsesBOMAndCRLFLikeDesktopOriginal() throws {
        let kit = makeKit()
        let data = RecoveryKitAdapter.data(for: kit)
        XCTAssertEqual(Array(data.prefix(3)), [0xEF, 0xBB, 0xBF])
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.hasSuffix("\r\n"))
        // BOM 뒤의 모든 줄바꿈이 CRLF여야 합니다(홀로 남은 LF 없음).
        XCTAssertFalse(text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        XCTAssertEqual(try RecoveryKitAdapter.kit(fromData: data), kit)
    }

    func testInvalidDataThrows() {
        XCTAssertThrowsError(
            try RecoveryKitAdapter.kit(fromData: Data([0xFF, 0xFE, 0xFD]))
        ) { error in
            XCTAssertEqual(error as? RecoveryKitAdapterError, .invalidTextEncoding)
        }
    }

    func testQRPayloadRoundTrip() throws {
        let kit = makeKit()
        let payload = RecoveryKitAdapter.qrPayload(for: kit)
        XCTAssertEqual(payload, RecoveryKitAdapter.text(for: kit))
        XCTAssertEqual(try RecoveryKitAdapter.kit(fromQRPayload: payload), kit)
    }

    #if canImport(CoreImage)
        func testQRImageGeneration() throws {
            let image = try RecoveryKitQRCode.cgImage(for: makeKit())
            XCTAssertGreaterThan(image.width, 0)
            XCTAssertGreaterThan(image.height, 0)
        }

        func testQRImageRejectsOversizedPayload() {
            let payload = String(
                repeating: "a",
                count: RecoveryKitQRCode.maximumPayloadByteCount + 1
            )
            XCTAssertThrowsError(try RecoveryKitQRCode.cgImage(payload: payload)) { error in
                XCTAssertEqual(error as? RecoveryKitAdapterError, .qrPayloadTooLarge)
            }
        }
    #endif

    func testCameraPermissionCheckerExists() {
        // 실제 권한 요청은 하지 않고 상태 조회 경계만 확인합니다.
        let checker = AVCameraPermissionChecker()
        _ = checker.authorizationStatus()
    }
}
