import VaultCore

/// 보관함 항목을 기기로 내려받습니다(이슈 #14, #18).
public extension BrowserViewModel {
    var canDownload: Bool {
        actions.download != nil
    }

    func download(items: [VaultBrowserItem]) async {
        guard let download = actions.download, !items.isEmpty, !isPreparingDownload else {
            return
        }
        isPreparingDownload = true
        defer { isPreparingDownload = false }
        do {
            if let location = try await download(items) {
                downloadNotice = "저장 위치: \(location)\n전송 탭에서 진행 상황을 보고 폴더를 열 수 있어요."
            }
        } catch {
            presentError(error)
        }
    }

    func dismissDownloadNotice() {
        downloadNotice = nil
    }
}
