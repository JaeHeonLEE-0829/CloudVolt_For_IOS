import Foundation
import UIKit
import VaultCore

/// 보관함 항목을 기기로 내려받는 연결부입니다(이슈 #14, #18).
///
/// 사용자가 고른 폴더에 복호화해 저장합니다. Drive에는 아무것도 쓰지 않습니다.
@MainActor
extension AppServiceIntegration {
    /// 내려받은 뒤 남겨 둘 여유 공간입니다.
    private static let downloadFreeSpaceMargin: Int64 = 200 * 1_024 * 1_024

    private nonisolated static let folderBookmarksKey = "download.folderBookmarks"

    // shortcut: 큐가 절대 경로를 저장하므로 앱을 업데이트하면 받던 파일은 실패합니다.
    // 받던 중 업데이트가 문제가 되면 문서 폴더 기준 상대 경로로 바꾸세요.
    /// 저장 위치의 표시 이름을 돌려줍니다. 위치 선택을 취소했으면 `nil`입니다.
    func startDownload(_ roots: [VaultBrowserItem]) async throws -> String? {
        let documents = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let folder: URL
        do {
            folder = try await pickDestinationFolder(
                startingAt: Self.downloadStartFolder(documents: documents)
            )
        } catch AppServiceError.destinationSelectionCancelled {
            return nil
        }
        Self.rememberDownloadFolder(folder)
        var candidates: [VaultBrowserItem] = []
        let folders = roots.filter(\.isDirectory)
        if !folders.isEmpty {
            let listing = try await DriveVaultListing(
                client: makeDriveClient(),
                crypt: makeCrypt()
            )
            for folder in folders {
                candidates += try await listing.descendants(of: folder)
            }
        }
        let device = UIDevice.current.model
        let location = VaultDownloadPlanner.location(of: folder.path, documentsPath: documents.path, deviceName: device)
        let reserved = await reservedDownloadPaths()
        var plan = VaultDownloadPlanner.plan(
            roots: roots,
            candidates: candidates,
            destination: folder,
            exists: { reserved.contains($0) || FileManager.default.fileExists(atPath: $0) }
        )
        let required = plan.totalBytes + Self.downloadFreeSpaceMargin
        if let available = Self.availableTemporaryByteCount(), available < required {
            throw AppServiceError.insufficientStorage
        }
        for directory in plan.directories {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        guard !plan.batch.items.isEmpty else {
            return location.display
        }
        plan.batch.destinationDisplay = location.display
        plan.batch.destinationPath = location.path
        try await transferEngineBox().enqueue(plan.batch)
        AppActivityLog.log(category: .transfer, message: "내려받기 시작 (파일 \(plan.batch.items.count)개)")
        return location.display
    }

    /// 큐에 남은 내려받기가 쓸 파일과 폴더의 경로입니다. 아직 만들지 않은 파일도 겹치면
    /// 두 전송이 같은 파일에 쓰게 되므로 새 이름을 고를 때 피합니다.
    private func reservedDownloadPaths() async -> Set<String> {
        let items = await transferEngineBox().makeActions().snapshot().batches.flatMap(\.items)
        var paths: Set<String> = []
        for item in items where item.direction == .download && item.state != .done {
            var url = URL(fileURLWithPath: item.destinationReference)
            for _ in item.relativePath.split(separator: "/") {
                paths.insert(url.path)
                url.deleteLastPathComponent()
            }
        }
        return paths
    }

    /// 내려받은 폴더를 파일 앱에서 엽니다.
    func openDownloadFolder(of batch: TransferBatch) -> Bool {
        var path = VaultDownloadPlanner.openPath(for: batch)
        if !path.hasPrefix("/") {
            path = URL.documentsDirectory.appending(path: path).path
        }
        return openDownloadLocation(RecentDownloadRecord(itemID: batch.id, locationDisplay: "", localPath: path))
    }

    /// 마지막에 고른 폴더에서 시작합니다. 앱의 최상위 폴더는 "열기"로 바로 열 수 없어
    /// 그 안의 `내려받기` 폴더를 대신 권합니다.
    private static func downloadStartFolder(documents: URL) throws -> URL {
        let last = resolvedDownloadFolders().last(where: {
            !VaultDownloadPlanner.location(of: $0.path, documentsPath: documents.path).path.isEmpty
        })
        if let last {
            return last
        }
        let folder = documents.appendingPathComponent("내려받기", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// 고른 폴더의 접근 권한을 켜고, 앱을 다시 열어도 이어받을 수 있게 북마크를 남깁니다.
    ///
    /// 전송은 뒤에서 계속되므로 접근 권한은 앱이 끝날 때까지 유지합니다.
    private static func rememberDownloadFolder(_ folder: URL) {
        _ = folder.startAccessingSecurityScopedResource()
        guard let bookmark = try? folder.bookmarkData() else {
            return
        }
        let others = resolvedDownloadFolders()
            .filter { $0.standardizedFileURL.path != folder.standardizedFileURL.path }
            .compactMap { try? $0.bookmarkData() }
        // 폴더가 끝없이 쌓이지 않게 최근 10곳만 남깁니다.
        UserDefaults.standard.set(Array((others + [bookmark]).suffix(10)), forKey: folderBookmarksKey)
    }

    private nonisolated static func resolvedDownloadFolders() -> [URL] {
        let bookmarks = UserDefaults.standard.array(forKey: folderBookmarksKey) as? [Data] ?? []
        return bookmarks.compactMap { data in
            var isStale = false
            return try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale)
        }
    }

    /// 저장된 큐를 이어받기 전에 고른 폴더들의 접근 권한을 다시 켭니다.
    nonisolated static func restoreDownloadFolderAccess() {
        for folder in resolvedDownloadFolders() {
            _ = folder.startAccessingSecurityScopedResource()
        }
    }
}
