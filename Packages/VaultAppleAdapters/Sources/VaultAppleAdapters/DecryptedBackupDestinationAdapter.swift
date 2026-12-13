import Foundation
import VaultCore

/// 전체 복호화 백업 목적지 폴더의 보안 범위 북마크입니다.
///
/// 문서 피커로 고른 로컬·외장 폴더를 앱 재실행 뒤에도 다시 열 수 있도록
/// 북마크 데이터와 표시 이름만 보관합니다. 경로는 저장하지 않습니다.
public struct DecryptedBackupDestinationBookmark: Codable, Equatable, Sendable {
    public var bookmarkData: Data
    /// 사용자에게 보여줄 폴더 이름입니다(NFC).
    public var displayName: String
    public var savedAt: Date

    public init(bookmarkData: Data, displayName: String, savedAt: Date) {
        self.bookmarkData = bookmarkData
        self.displayName = displayName.precomposedStringWithCanonicalMapping
        self.savedAt = savedAt
    }
}

/// 목적지 북마크를 JSON 파일에 보관하는 저장소입니다.
///
/// 기준 디렉터리는 App Group 컨테이너를 주입하세요.
public struct FileDecryptedBackupDestinationStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("decrypted-backup-destination.json")
    }

    public func loadBookmark() throws -> DecryptedBackupDestinationBookmark? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        return try? JSONDecoder().decode(
            DecryptedBackupDestinationBookmark.self,
            from: data
        )
    }

    public func saveBookmark(_ bookmark: DecryptedBackupDestinationBookmark) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(bookmark).write(to: fileURL, options: [.atomic])
    }

    public func clearBookmark() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}

/// 보안 범위 북마크 생성·해석·접근 범위 관리입니다.
///
/// iOS에서는 최소 북마크, macOS에서는 보안 범위 북마크를 씁니다.
/// Apple 플랫폼이 아닌 환경에서는 경로 데이터를 북마크 대용으로 써서
/// 같은 코드 경로가 Linux 테스트에서도 동작합니다.
public enum SecurityScopedDestinationAccess {
    /// 문서 피커로 고른 폴더 URL에서 북마크를 만듭니다.
    ///
    /// 피커가 준 URL은 접근 범위를 연 상태로 넘겨야 합니다.
    public static func makeBookmark(
        for url: URL,
        now: Date = Date()
    ) throws -> DecryptedBackupDestinationBookmark {
        #if os(macOS)
            let data = try url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        #elseif os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
            let data = try url.bookmarkData(
                options: [.minimalBookmark],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        #else
            let data = Data(url.path.utf8)
        #endif
        return DecryptedBackupDestinationBookmark(
            bookmarkData: data,
            displayName: url.lastPathComponent,
            savedAt: now
        )
    }

    /// 북마크를 폴더 URL로 해석합니다. 오래된 북마크면 `isStale`이 참입니다.
    public static func resolveBookmark(
        _ bookmark: DecryptedBackupDestinationBookmark
    ) throws -> (url: URL, isStale: Bool) {
        #if os(macOS)
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmark.bookmarkData,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            return (url, isStale)
        #elseif os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmark.bookmarkData,
                options: [.withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            return (url, isStale)
        #else
            guard let path = String(data: bookmark.bookmarkData, encoding: .utf8),
                  !path.isEmpty
            else {
                throw DecryptedBackupError.destinationAccessDenied
            }
            return (URL(fileURLWithPath: path, isDirectory: true), false)
        #endif
    }

    /// 보안 범위 접근을 연 상태로 작업을 실행하고 끝나면 닫습니다.
    public static func withAccess<T: Sendable>(
        to url: URL,
        _ body: @Sendable () async throws -> T
    ) async throws -> T {
        #if canImport(Darwin)
            // 앱 컨테이너 안 폴더처럼 보안 범위가 아닌 URL은 시작이
            // `false`여도 접근할 수 있으므로, 실패로 단정하지 않습니다.
            // 실제 접근 불가는 파일 쓰기 단계에서 한국어 오류로 드러납니다.
            let didStartAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            return try await body()
        #else
            return try await body()
        #endif
    }

    /// 목적지 볼륨의 여유 공간입니다. 알 수 없으면 `nil`입니다.
    public static func availableCapacityBytes(at url: URL) -> Int64? {
        #if canImport(Darwin)
            let values = try? url.resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]
            )
            return values?.volumeAvailableCapacityForImportantUsage
        #else
            return nil
        #endif
    }
}

/// 저장된 목적지 북마크로 전체 복호화 백업을 실행하는 러너입니다.
///
/// 북마크 해석 → 보안 범위 접근 → 엔진 실행 → 오래된 북마크 갱신까지
/// 한 번에 수행합니다. 문서 피커 UI는 앱이 띄우고, 고른 URL을
/// `saveDestination(url:)`로 넘기면 됩니다.
public struct DecryptedBackupDestinationRunner: Sendable {
    private let service: DecryptedVaultBackupService
    private let store: FileDecryptedBackupDestinationStore

    public init(
        service: DecryptedVaultBackupService,
        store: FileDecryptedBackupDestinationStore
    ) {
        self.service = service
        self.store = store
    }

    /// 문서 피커로 고른 폴더를 목적지로 저장합니다.
    public func saveDestination(url: URL, now: Date = Date()) throws {
        let bookmark = try SecurityScopedDestinationAccess.makeBookmark(for: url, now: now)
        try store.saveBookmark(bookmark)
    }

    /// 저장된 목적지의 표시 이름입니다. 없으면 `nil`입니다.
    public func savedDestinationDisplayName() throws -> String? {
        try store.loadBookmark()?.displayName
    }

    public func clearDestination() throws {
        try store.clearBookmark()
    }

    /// 저장된 목적지로 백업을 실행합니다.
    public func run(
        conflictPolicy: TransferConflictPolicy = .keepBoth,
        progress: @escaping @Sendable (DecryptedBackupProgress) async -> Void = { _ in }
    ) async throws -> DecryptedBackupResult {
        guard let bookmark = try store.loadBookmark() else {
            throw DecryptedBackupError.destinationAccessDenied
        }
        let resolved = try SecurityScopedDestinationAccess.resolveBookmark(bookmark)
        let service = service
        let store = store
        return try await SecurityScopedDestinationAccess.withAccess(to: resolved.url) {
            let result = try await service.run(
                destinationDirectory: resolved.url,
                conflictPolicy: conflictPolicy,
                progress: progress
            )
            if resolved.isStale {
                // 접근 범위가 열린 동안 새 북마크로 교체해 다음 실행을 보장합니다.
                if let refreshed = try? SecurityScopedDestinationAccess.makeBookmark(
                    for: resolved.url
                ) {
                    try? store.saveBookmark(refreshed)
                }
            }
            return result
        }
    }

    /// 진행 중인 백업을 취소합니다.
    public func cancel() async {
        await service.cancel()
    }
}
