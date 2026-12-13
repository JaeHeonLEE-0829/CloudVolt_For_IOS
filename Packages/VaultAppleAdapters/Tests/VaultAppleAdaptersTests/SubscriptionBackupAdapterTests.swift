import Foundation
import VaultAppleAdapters
import VaultCore
import VaultCrypto
import XCTest

/// 구독 알림 스케줄러 경계와 복호화 백업 목적지 북마크 테스트입니다.
///
/// `UNUserNotificationCenter` 실구현은 Apple 플랫폼에서만 컴파일되므로,
/// 여기서는 플랫폼 공통 경계(팩토리·북마크 저장·러너)를 검증합니다.
final class SubscriptionBackupAdapterTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("subscription-backup-adapter-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempDirectory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    func testSchedulerFactoryReturnsUsableScheduler() async throws {
        let scheduler = makeSubscriptionNotificationScheduler()
        // 권한 허용 여부는 플랫폼마다 다르지만 호출 자체는 성공해야 합니다.
        _ = try await scheduler.requestAuthorization()
        try await scheduler.replaceSubscriptionNotifications([
            SubscriptionNotificationRequest(alert: .overQuota, fireDate: nil),
        ])
        try await scheduler.cancelSubscriptionNotifications()
    }

    func testDestinationBookmarkStoreRoundTrip() throws {
        let destination = tempDirectory.appendingPathComponent("외장 백업", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let store = FileDecryptedBackupDestinationStore(directory: tempDirectory)

        XCTAssertNil(try store.loadBookmark())
        let bookmark = try SecurityScopedDestinationAccess.makeBookmark(for: destination)
        XCTAssertEqual(bookmark.displayName, "외장 백업")
        try store.saveBookmark(bookmark)

        let loaded = try store.loadBookmark()
        XCTAssertEqual(loaded?.displayName, "외장 백업")
        let resolved = try SecurityScopedDestinationAccess.resolveBookmark(
            XCTUnwrap(loaded)
        )
        XCTAssertEqual(
            resolved.url.standardizedFileURL.path,
            destination.standardizedFileURL.path
        )

        try store.clearBookmark()
        XCTAssertNil(try store.loadBookmark())
    }

    func testRunnerBacksUpToSavedDestination() async throws {
        let crypt = VaultCrypt(password: "adapter-password", password2: "adapter-salt")
        let plain = Data("외장 저장소 백업".utf8)
        let cipher = try crypt.encrypt(plain)
        let entry = DecryptedBackupEntry(
            id: "file-1",
            relativePath: "메모.txt",
            isDirectory: false,
            plainBytes: Int64(plain.count),
            cipherBytes: Int64(cipher.count)
        )
        let engine = DecryptedVaultBackupEngine(
            crypt: crypt,
            sourceProvider: FixedCipherSourceProvider(cipher: cipher)
        )
        let service = DecryptedVaultBackupService(
            engine: engine,
            listing: StaticDecryptedBackupListing(entries: [entry])
        )
        let store = FileDecryptedBackupDestinationStore(directory: tempDirectory)
        let runner = DecryptedBackupDestinationRunner(service: service, store: store)

        let destination = tempDirectory.appendingPathComponent("목적지", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try runner.saveDestination(url: destination)
        XCTAssertEqual(try runner.savedDestinationDisplayName(), "목적지")

        let result = try await runner.run()
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(
            try String(
                contentsOf: destination.appendingPathComponent("메모.txt"),
                encoding: .utf8
            ),
            "외장 저장소 백업"
        )
    }

    func testRunnerWithoutDestinationThrowsKoreanError() async {
        let crypt = VaultCrypt(password: "adapter-password", password2: "adapter-salt")
        let engine = DecryptedVaultBackupEngine(
            crypt: crypt,
            sourceProvider: FixedCipherSourceProvider(cipher: Data())
        )
        let service = DecryptedVaultBackupService(
            engine: engine,
            listing: StaticDecryptedBackupListing(entries: [])
        )
        let runner = DecryptedBackupDestinationRunner(
            service: service,
            store: FileDecryptedBackupDestinationStore(directory: tempDirectory)
        )
        do {
            _ = try await runner.run()
            XCTFail("목적지가 없으면 오류가 나야 합니다")
        } catch let error as DecryptedBackupError {
            XCTAssertEqual(error, .destinationAccessDenied)
        } catch {
            XCTFail("예상과 다른 오류입니다: \(error)")
        }
    }
}

private struct FixedCipherSourceProvider: DecryptedBackupCipherSourceProviding {
    var cipher: Data

    func cipherSource(
        for _: DecryptedBackupEntry
    ) async throws -> DecryptedBackupCipherSource {
        DecryptedBackupCipherSource(
            source: MemoryChunkSource(data: cipher),
            cipherBytes: Int64(cipher.count)
        )
    }
}
