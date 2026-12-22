import Foundation
import VaultCore

/// 사진 앱 저장이 끝난 결과입니다.
public enum PhotoSaveOutcome: Equatable, Sendable {
    /// 사진 앱에 저장했습니다.
    case saved
    /// 사용자가 진행 중에 취소했습니다. 사진 앱에는 아무것도 추가되지 않았습니다.
    case cancelled
    /// 저장하지 못했습니다. 화면에 보여 줄 오류 문구는 `errorMessage`에 있습니다.
    case failed
}

/// 사진·동영상 원본을 사진 앱이나 공유 시트로 내보냅니다.
public extension MediaViewModel {
    /// 확인 창에서 저장을 고른 뒤 부릅니다. 진행률·취소를 다루도록 작업을 직접 보관합니다.
    ///
    /// 무거운 원본을 복호화해 옮기는 일이므로, 화면은 이 메서드 대신 `startSaveToPhotos()`로
    /// 시작하고 진행 중에는 `cancelSaveToPhotos()`로 멈출 수 있습니다.
    func startSaveToPhotos() {
        guard let item = currentItem, !isExportingOriginal else {
            return
        }
        saveOutcome = nil
        // 작업이 실제로 돌기 전부터 저장 중으로 둡니다. 그 사이에 한 번 더 누르거나 뷰어를 닫거나
        // 공유를 눌러도 확인한 이 항목의 저장이 조용히 사라지지 않습니다.
        isSavingToPhotos = true
        saveTask = Task { [weak self] in
            guard let self else {
                return
            }
            let outcome = await performSaveToPhotos(item)
            saveTask = nil
            saveOutcome = outcome
        }
    }

    /// 진행 중인 사진 앱 저장을 취소합니다.
    ///
    /// 다운로드·복호화 작업을 멈추고, 사진 앱에 넘기기 전에 중단해 임시 파일을 지웁니다.
    func cancelSaveToPhotos() {
        guard let saveTask else {
            return
        }
        isCancellingSave = true
        saveTask.cancel()
    }

    /// 현재 사진·동영상을 사진 앱에 저장합니다.
    ///
    /// 실제로 저장됐을 때만 `true`를 돌려줍니다. 화면은 이 값으로만 "저장했어요"를
    /// 띄워야 합니다. 저장이 도는 동안 다시 누른 요청은 무시합니다.
    @discardableResult
    func saveToPhotos() async -> Bool {
        guard let item = currentItem, !isExportingOriginal else {
            return false
        }
        return await performSaveToPhotos(item) == .saved
    }

    /// 사진 앱에 저장하는 실제 작업입니다.
    ///
    /// 작업이 취소됐거나 어댑터가 취소를 알리면 `.cancelled`를 돌려줘, 화면이 오류와 구분해 안내합니다.
    private func performSaveToPhotos(_ item: VaultBrowserItem) async -> PhotoSaveOutcome {
        isSavingToPhotos = true
        saveProgress = 0
        defer {
            isSavingToPhotos = false
            isCancellingSave = false
            saveProgress = 0
        }
        do {
            try await actions.saveToPhotos(item) { [weak self] fraction in
                await self?.updateSaveProgress(fraction)
            }
            return .saved
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard !Task.isCancelled else {
                return .cancelled
            }
            errorMessage = Self.userMessage(
                for: error,
                fallback: "사진 앱에 저장하지 못했어요. 사진 접근 권한을 확인해 주세요."
            )
            return .failed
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

    private func updateSaveProgress(_ fraction: Double) {
        guard isSavingToPhotos else {
            return
        }
        saveProgress = min(max(fraction, 0), 1)
    }

    private func updateShareProgress(_ fraction: Double) {
        shareProgress = fraction
    }
}
