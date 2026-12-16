import VaultCore

/// 올릴 항목을 고르는 곳입니다.
public enum UploadSource: Sendable {
    case files
    case photos
}

/// 기기의 파일과 사진을 지금 폴더로 올립니다(이슈 #36).
public extension BrowserViewModel {
    var canUpload: Bool {
        actions.upload != nil
    }

    func upload(from source: UploadSource) async {
        guard let upload = actions.upload, !isPreparingUpload else {
            return
        }
        isPreparingUpload = true
        defer { isPreparingUpload = false }
        do {
            try await upload(source, currentPath)
        } catch {
            presentError(error)
        }
    }
}
