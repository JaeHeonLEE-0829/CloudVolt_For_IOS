import Foundation
import VaultCore

/// 사진·동영상 원본을 사진 앱이나 공유 시트로 내보냅니다.
public extension MediaViewModel {
    /// 현재 사진·동영상을 사진 앱에 저장합니다.
    ///
    /// 실제로 저장됐을 때만 `true`를 돌려줍니다. 화면은 이 값으로만 "저장했어요"를
    /// 띄워야 합니다. 저장이 도는 동안 다시 누른 요청은 무시합니다.
    @discardableResult
    func saveToPhotos() async -> Bool {
        guard let item = currentItem, !isExportingOriginal else {
            return false
        }
        isSavingToPhotos = true
        defer { isSavingToPhotos = false }
        do {
            try await actions.saveToPhotos(item)
            return true
        } catch is CancellationError {
            return false
        } catch {
            errorMessage = Self.userMessage(
                for: error,
                fallback: "사진 앱에 저장하지 못했어요. 사진 접근 권한을 확인해 주세요."
            )
            return false
        }
    }

    /// 저장과 공유는 같은 임시 폴더를 쓰므로 한 번에 하나만 합니다.
    internal var isExportingOriginal: Bool {
        isSavingToPhotos || isPreparingShare
    }

    /// 현재 사진·동영상의 원본을 공유 시트에 넘길 파일로 만듭니다.
    ///
    /// 만드는 동안 뷰어를 닫거나 다른 항목으로 넘겼으면 파일을 지우고 `nil`을 돌려줍니다.
    func prepareShareFile() async -> URL? {
        guard let item = currentItem, let exportFile = actions.exportFile, !isExportingOriginal else {
            return nil
        }
        isPreparingShare = true
        shareProgress = 0
        defer { isPreparingShare = false }
        do {
            let url = try await exportFile(item) { [weak self] fraction in
                await self?.updateShareProgress(fraction)
            }
            guard !Task.isCancelled, currentItem?.id == item.id else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            return url
        } catch is CancellationError {
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            errorMessage = Self.userMessage(
                for: error,
                fallback: "공유할 파일을 준비하지 못했어요. 잠시 후 다시 시도해 주세요."
            )
            return nil
        }
    }

    private func updateShareProgress(_ fraction: Double) {
        shareProgress = fraction
    }
}
