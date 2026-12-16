import VaultCore

/// 보관함 항목을 기기로 내려받습니다(이슈 #14, #18).
public extension BrowserViewModel {
    var canDownload: Bool {
        actions.download != nil
    }

    func download(items: [VaultBrowserItem]) async {
        guard let download = actions.download, !items.isEmpty else {
            return
        }
        // 하위 목록을 다 모르는 폴더를 받으면 일부 파일이 조용히 빠집니다.
        if items.contains(where: \.isDirectory), !hasCompleteLiveListing {
            errorMessage = "아직 보관함 목록을 불러오고 있어요. 다 불러온 뒤 폴더를 내려받아 주세요."
            return
        }
        do {
            if let location = try await download(items, allItems) {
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
