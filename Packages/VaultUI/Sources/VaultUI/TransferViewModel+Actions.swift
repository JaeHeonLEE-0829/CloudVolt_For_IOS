import Foundation
import VaultCore

/// 전송 제어 액션입니다. 각 액션 뒤 스냅샷을 새로고침합니다.
@MainActor
public extension TransferViewModel {
    // MARK: - 액션

    /// 내려받은 폴더를 파일 앱에서 엽니다.
    func openDestination(of batch: TransferBatch) async {
        if await !actions.openDestination(batch) {
            errorMessage = "폴더를 열지 못했어요. 폴더를 옮기거나 지웠는지 확인해 주세요."
        }
    }

    func pauseAll() async {
        await actions.pauseAll()
        await refresh()
    }

    func resumeAll() async {
        await actions.resumeAll()
        await refresh()
    }

    func pause(batchID: String) async {
        await actions.pauseBatch(batchID)
        await refresh()
    }

    func resume(batchID: String) async {
        await actions.resumeBatch(batchID)
        await refresh()
    }

    func cancel(batchID: String) async {
        await actions.cancelBatch(batchID)
        await refresh()
    }

    func pause(itemID: String) async {
        await actions.pauseItem(itemID)
        await refresh()
    }

    func resume(itemID: String) async {
        await actions.resumeItem(itemID)
        await refresh()
    }

    func cancel(itemID: String) async {
        await actions.cancelItem(itemID)
        await refresh()
    }

    func retry(itemID: String) async {
        await actions.retryItem(itemID)
        await refresh()
    }

    func retryFailed() async {
        await actions.retryFailed()
        await refresh()
    }

    func moveToFront(itemID: String) async {
        await actions.moveToFront(itemID)
        await refresh()
    }

    func clearCompleted() async {
        await actions.clearCompleted()
        await refresh()
    }

    /// 충돌 항목을 사용자가 고른 정책으로 해결합니다. 기본값은 없습니다.
    func resolveConflict(policy: TransferConflictPolicy) async {
        guard let conflictItem else {
            showsConflictDialog = false
            return
        }
        showsConflictDialog = false
        dismissedConflictItemID = conflictItem.id
        await actions.resolveConflict(conflictItem.id, policy)
        await refresh()
    }

    /// 다이얼로그를 닫아도 항목은 `asking` 상태로 남습니다.
    func dismissConflictDialog() {
        showsConflictDialog = false
        dismissedConflictItemID = conflictItem?.id
    }

    /// 닫았던 충돌 다이얼로그를 다시 엽니다.
    func presentConflictDialog() {
        guard conflictItem != nil else {
            return
        }
        dismissedConflictItemID = nil
        showsConflictDialog = true
    }

    func setPerfLevel(_ level: TransferPerfLevel) async {
        await actions.setPerfLevel(level)
        await refresh()
    }

    /// 방향별 속도 상한을 MB/s로 설정합니다. `nil`이면 제한 없음입니다.
    func setRateLimit(
        direction: TransferDirection,
        megabytesPerSecond: Double?
    ) async {
        // 1바이트가 안 되면 "제한 없음"이 되고, 너무 크면 정수로 바꾸다 앱이 꺼집니다.
        if let megabytesPerSecond, !(megabytesPerSecond * 1_048_576 >= 1 && megabytesPerSecond <= 1_000_000) {
            errorMessage = "속도 제한은 0보다 크고 1,000,000 이하인 숫자로 입력해 주세요."
            return
        }
        errorMessage = nil
        let bytes = megabytesPerSecond.map { Int64($0 * 1_048_576) }
        switch direction {
        case .upload:
            await actions.setRateLimits(bytes, snapshot.downloadLimitBytesPerSecond)
        case .download:
            await actions.setRateLimits(snapshot.uploadLimitBytesPerSecond, bytes)
        }
        await refresh()
    }

    func dismissError() {
        errorMessage = nil
    }
}
