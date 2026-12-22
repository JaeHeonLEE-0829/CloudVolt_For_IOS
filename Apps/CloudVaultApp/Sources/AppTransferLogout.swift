import Foundation
import VaultCore

@MainActor
extension AppServiceIntegration {
    /// 로그아웃할 때 전송을 멈추고 대기열, 올릴 사본, 받다 만 파일을 지웁니다. 다 받은 파일은 남깁니다.
    ///
    /// 연결 정보를 지운 뒤에 부르세요. 그래야 그사이 화면이 새 엔진을 만들지 못합니다.
    func discardTransfers() async {
        let fileManager = FileManager.default
        let queueURL = transferQueueURL()
        // 기다리는 사이 다시 로그인해 만든 사본은 건드리지 않게 지금 있는 것만 지웁니다.
        let copies = (try? fileManager.contentsOfDirectory(
            at: AppSharedStorage.uploadStagingDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        do {
            let hadEngine = try await transferEngineBox().discard()
            if !hadEngine {
                let store = JSONTransferQueueStore(fileURL: queueURL, documentsPath: URL.documentsDirectory.path)
                if let stored = try await store.load() {
                    Self.restoreDownloadFolderAccess()
                    TransferEngine.removePartialDownloads(in: stored.batches)
                }
                try? fileManager.removeItem(at: queueURL)
            }
        } catch {
            // 빈 대기열을 저장하지 못했거나 읽지 못했습니다. 다음 계정이 잇지 않게 파일째 지웁니다.
            try? fileManager.removeItem(at: queueURL)
        }
        try? fileManager.removeItem(at: queueURL.appendingPathExtension("damaged"))
        for copy in copies {
            try? fileManager.removeItem(at: copy)
            // 멈추던 업로드가 방금 남겼을 수 있는 이어 올리기 정보입니다.
            try? fileManager.removeItem(at: copy.appendingPathExtension("resume"))
        }
    }
}
