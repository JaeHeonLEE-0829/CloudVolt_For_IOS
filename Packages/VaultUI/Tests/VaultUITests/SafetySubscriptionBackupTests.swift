import Foundation
import VaultCore
import VaultUI
import XCTest

/// 구독 알림 스누즈와 전체 복호화 백업 진행·취소 UI 테스트입니다.
@MainActor
final class SafetySubscriptionBackupTests: XCTestCase {
    func testSnoozeSubscriptionAlertUpdatesStatus() async {
        let viewModel = SafetyViewModel()
        await viewModel.load()
        XCTAssertNil(viewModel.subscriptionStatus.snoozedUntil)

        await viewModel.snoozeSubscriptionAlert()

        XCTAssertNotNil(viewModel.subscriptionStatus.snoozedUntil)
        XCTAssertEqual(viewModel.statusMessage, "내일 아침 9시에 다시 알려드릴게요.")
        XCTAssertNil(viewModel.errorMessage)
    }

    func testSaveSubscriptionExpiryDateUpdatesStatus() async {
        let viewModel = SafetyViewModel()
        await viewModel.load()

        let expiry = Date().addingTimeInterval(3 * 86_400)
        await viewModel.saveSubscriptionExpiryDate(expiry)

        XCTAssertEqual(viewModel.subscriptionStatus.endsAt, expiry)
        XCTAssertEqual(
            viewModel.subscriptionStatus.alert,
            .endingSoon(daysLeft: 3)
        )
        XCTAssertEqual(
            viewModel.statusMessage,
            "구독 종료일을 저장했어요. 종료 7일 전과 종료일에 알려드릴게요."
        )
        XCTAssertFalse(viewModel.isSavingSubscriptionExpiryDate)
        XCTAssertNil(viewModel.errorMessage)

        await viewModel.saveSubscriptionExpiryDate(nil)

        XCTAssertNil(viewModel.subscriptionStatus.endsAt)
        XCTAssertEqual(viewModel.subscriptionStatus.alert, .none)
        XCTAssertEqual(
            viewModel.statusMessage,
            "구독 종료일을 지웠어요. 종료 알림도 해제했어요."
        )
    }

    func testSaveSubscriptionExpiryDateFailureShowsError() async {
        var actions = SafetyActions.mock
        actions.saveSubscriptionExpiryDate = { _ in
            throw SafetyExpiryTestError.failed
        }
        let viewModel = SafetyViewModel(actions: actions)

        await viewModel.saveSubscriptionExpiryDate(Date())

        XCTAssertEqual(viewModel.errorMessage, "구독 종료일을 저장하지 못했어요.")
        XCTAssertFalse(viewModel.isSavingSubscriptionExpiryDate)
    }

    func testSnoozeWithoutAlertShowsError() async {
        var actions = SafetyActions.mock
        actions.snoozeSubscriptionAlert = { nil }
        let viewModel = SafetyViewModel(actions: actions)

        await viewModel.snoozeSubscriptionAlert()

        XCTAssertEqual(viewModel.errorMessage, "미룰 구독 알림이 없어요.")
    }

    func testDecryptedBackupProgressAndResult() async {
        let viewModel = SafetyViewModel()
        await viewModel.loadDecryptedBackupPlan()
        viewModel.setDecryptedBackupConflictPolicy(.skip)
        XCTAssertEqual(viewModel.decryptedBackupConflictPolicy, .skip)

        await viewModel.startDecryptedBackup()

        XCTAssertEqual(viewModel.decryptedBackupProgress?.fraction, 1)
        XCTAssertEqual(
            viewModel.decryptedBackupResult?.writtenFileCount,
            SafetyMockData.decryptedBackupPlan.itemCount
        )
        XCTAssertEqual(viewModel.decryptedBackupResult?.failureCount, 0)
        XCTAssertFalse(viewModel.isStartingDecryptedBackup)
    }

    func testDecryptedBackupCancellation() async {
        let gate = BackupGate()
        var actions = SafetyActions.mock
        actions.runDecryptedBackup = { _, progress in
            await progress(
                SafetyDecryptedBackupProgress(
                    completedFileCount: 1,
                    totalFileCount: 10,
                    completedBytes: 10,
                    totalBytes: 100,
                    currentRelativePath: "사진/a.jpg"
                )
            )
            await gate.wait()
            return SafetyDecryptedBackupResult(
                writtenFileCount: 1,
                wasCancelled: true
            )
        }
        actions.cancelDecryptedBackup = {
            await gate.release()
        }
        let viewModel = SafetyViewModel(actions: actions)
        await viewModel.loadDecryptedBackupPlan()

        let runTask = Task { await viewModel.startDecryptedBackup() }
        // 진행 상태가 채워질 때까지 기다립니다.
        for _ in 0 ..< 100 where viewModel.decryptedBackupProgress?.completedFileCount != 1 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(viewModel.isStartingDecryptedBackup)
        XCTAssertEqual(
            viewModel.decryptedBackupProgress?.currentRelativePath,
            "사진/a.jpg"
        )

        await viewModel.cancelDecryptedBackup()
        await runTask.value

        XCTAssertEqual(viewModel.decryptedBackupResult?.wasCancelled, true)
        XCTAssertEqual(viewModel.statusMessage, "전체 복호화 백업을 취소했어요.")
        XCTAssertFalse(viewModel.isStartingDecryptedBackup)
    }

    func testCoreMappingInitializers() {
        let progress = SafetyDecryptedBackupProgress(
            progress: DecryptedBackupProgress(
                completedFileCount: 2,
                totalFileCount: 4,
                completedBytes: 50,
                totalBytes: 100,
                currentRelativePath: "메모.txt"
            )
        )
        XCTAssertEqual(progress.fraction, 0.5)

        let result = SafetyDecryptedBackupResult(
            result: DecryptedBackupResult(
                writtenFileCount: 3,
                skippedFileCount: 1,
                writtenBytes: 100,
                failures: [
                    DecryptedBackupFailure(relativePath: "a.txt", message: "실패"),
                ]
            )
        )
        XCTAssertEqual(result.failureCount, 1)
        XCTAssertTrue(result.koreanSummary.contains("실패"))
    }
}

/// 종료일 저장 실패를 흉내 내는 오류입니다.
private enum SafetyExpiryTestError: Error {
    case failed
}

/// 백업 실행을 붙잡아 두는 게이트입니다.
private actor BackupGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isReleased = false

    func wait() async {
        if isReleased {
            return
        }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func release() {
        isReleased = true
        continuation?.resume()
        continuation = nil
    }
}
