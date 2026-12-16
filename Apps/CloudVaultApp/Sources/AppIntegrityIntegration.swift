import Foundation
import VaultAppleAdapters
import VaultCore
import VaultUI

/// 무결성 검사를 실제 보관함에 연결합니다(#37). Drive에서 읽기만 합니다.
extension AppServiceIntegration {
    nonisolated static func makeIntegrityActions() -> IntegrityVerifyActions {
        IntegrityVerifyActions(
            list: { item, found in
                do {
                    return try await makeIntegrityVerifier().list(item, found: found)
                } catch {
                    if !(error is CancellationError) {
                        AppActivityLog.logFailure(category: .browser, action: "무결성 검사 목록 확인", error: error)
                    }
                    throw error
                }
            },
            run: { level, files, progress in
                let verifier = try await makeIntegrityVerifier()
                let results = await verifier.run(level: level, files: files, progress: progress)
                let damaged = results.count { $0.status == .damaged }
                let unchecked = results.count { $0.status == .unchecked }
                AppActivityLog.log(
                    category: .browser,
                    level: damaged + unchecked > 0 ? .warning : .info,
                    message: "무결성 검사(\(level.rawValue)): 파일 \(files.count)개 중 \(results.count)개 확인, "
                        + "손상 \(damaged)개, 확인 못 함 \(unchecked)개"
                )
                return results
            }
        )
    }

    private nonisolated static func makeIntegrityVerifier() async throws -> IntegrityVerifier {
        try await IntegrityVerifier(
            source: makeDriveClient(secretStore: KeychainSecretStore()),
            crypt: makeCrypt(secretStore: KeychainSecretStore())
        )
    }
}
