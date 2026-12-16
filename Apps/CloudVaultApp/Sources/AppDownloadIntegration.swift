import Foundation
import VaultCore

/// 보관함 항목을 기기로 내려받는 연결부입니다(이슈 #14, #18).
///
/// 앱의 문서 폴더에 복호화해 저장하므로 파일 앱의 "나의 iPhone > CloudVault"에서
/// 볼 수 있습니다. Drive에는 아무것도 쓰지 않습니다.
@MainActor
extension AppServiceIntegration {
    /// 내려받은 뒤 남겨 둘 여유 공간입니다.
    private static let downloadFreeSpaceMargin: Int64 = 200 * 1_024 * 1_024

    // shortcut: 큐가 절대 경로를 저장하므로 앱을 업데이트하면 받던 파일은 실패합니다.
    // 받던 중 업데이트가 문제가 되면 문서 폴더 기준 상대 경로로 바꾸세요.
    func startDownload(roots: [VaultBrowserItem], candidates: [VaultBrowserItem]) async throws {
        let documents = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let plan = VaultDownloadPlanner.plan(
            roots: roots,
            candidates: candidates,
            destination: documents,
            exists: { FileManager.default.fileExists(atPath: $0) }
        )
        let required = plan.totalBytes + Self.downloadFreeSpaceMargin
        if let available = Self.availableTemporaryByteCount(), available < required {
            throw AppServiceError.insufficientStorage
        }
        for directory in plan.directories {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        guard !plan.batch.items.isEmpty else {
            return
        }
        try await transferEngineBox().enqueue(plan.batch)
        AppActivityLog.log(category: .transfer, message: "내려받기 시작 (파일 \(plan.batch.items.count)개)")
    }
}
