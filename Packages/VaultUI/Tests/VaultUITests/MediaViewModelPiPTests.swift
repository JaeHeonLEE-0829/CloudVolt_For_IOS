import Foundation
import VaultCore
import VaultUI
import XCTest

/// PiP 반복·항목 전환·자가 복구에서 `MediaViewModel`이 이전 세션 콜백을 거절하고
/// 현재 항목과 타임라인을 지키는지 확인하는 경계 테스트입니다.
@MainActor
final class MediaViewModelPiPTests: XCTestCase {
    private func item(id: String, name: String) -> VaultBrowserItem {
        VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: false,
            size: 1_000,
            path: "/\(name)"
        )
    }

    private func streamingActions() -> MediaActions {
        MediaActions(streamURL: { item in
            URL(string: "http://127.0.0.1:9/\(item.id).mp4")
        })
    }

    func testPlaybackTokenRejectsCallbacksFromPreviousItem() async throws {
        let actions = streamingActions()
        let viewModel = MediaViewModel(actions: actions)
        let items = [
            item(id: "videoA", name: "가.mp4"),
            item(id: "videoB", name: "나.mp4"),
        ]
        viewModel.open(item: items[0], in: items)
        await viewModel.loadCurrentContent()
        let tokenA = viewModel.playbackToken
        XCTAssertEqual(tokenA?.itemID, "videoA")
        XCTAssertNotNil(tokenA)

        XCTAssertTrue(try viewModel.reportDuration(100, token: XCTUnwrap(tokenA)))
        viewModel.togglePlay()
        XCTAssertTrue(try viewModel.syncPlaybackPosition(42, token: XCTUnwrap(tokenA)))
        XCTAssertEqual(viewModel.position, 42, accuracy: 0.001)

        // 다른 영상으로 넘기면 이전 영상의 콜백(시간·길이·재생 여부·오류)은 모두 거절됩니다.
        viewModel.goTo(itemID: "videoB")
        await viewModel.loadCurrentContent()
        let tokenB = viewModel.playbackToken
        XCTAssertEqual(tokenB?.itemID, "videoB")
        XCTAssertNotEqual(tokenA?.generation, tokenB?.generation)

        XCTAssertFalse(try viewModel.syncPlaybackPosition(88, token: XCTUnwrap(tokenA)))
        XCTAssertFalse(try viewModel.syncPlaybackState(isPlaying: true, token: XCTUnwrap(tokenA)))
        XCTAssertFalse(try viewModel.reportDuration(999, token: XCTUnwrap(tokenA)))
        XCTAssertFalse(try viewModel.reportPlaybackFailure(errorDomain: "NSURLErrorDomain", errorCode: -1, token: XCTUnwrap(tokenA)))
        XCTAssertEqual(viewModel.position, 0, accuracy: 0.001)
        XCTAssertEqual(viewModel.duration, 0, accuracy: 0.001)
        XCTAssertFalse(viewModel.isPlaying)

        // 새 영상의 콜백은 정상 반영됩니다.
        XCTAssertTrue(try viewModel.reportDuration(120, token: XCTUnwrap(tokenB)))
        XCTAssertTrue(try viewModel.syncPlaybackPosition(7, token: XCTUnwrap(tokenB)))
        XCTAssertEqual(viewModel.position, 7, accuracy: 0.001)
        XCTAssertEqual(viewModel.duration, 120, accuracy: 0.001)
    }

    func testRecoverPlaybackRenewsSessionAndKeepsItemAndPosition() async throws {
        let viewModel = MediaViewModel(actions: streamingActions())
        let items = [
            item(id: "videoA", name: "가.mp4"),
            item(id: "videoB", name: "나.mp4"),
        ]
        viewModel.open(item: items[0], in: items)
        await viewModel.loadCurrentContent()
        let before = try XCTUnwrap(viewModel.playbackToken)
        viewModel.reportDuration(120, token: before)
        viewModel.togglePlay()
        viewModel.syncPlaybackPosition(42, token: before)

        // 플랜 B: 재생 중 항목·위치·재생 여부는 유지하고 세대만 새로 엽니다.
        let recovered = viewModel.recoverPlayback()
        XCTAssertEqual(recovered?.itemID, "videoA")
        XCTAssertGreaterThan(recovered?.generation ?? 0, before.generation)
        XCTAssertEqual(viewModel.currentItem?.id, "videoA")
        XCTAssertEqual(viewModel.position, 42, accuracy: 0.001)
        XCTAssertTrue(viewModel.isPlaying)
        XCTAssertEqual(viewModel.recoveryCount, 1)
        XCTAssertEqual(viewModel.lastRecoveryReason, .userRequested)
        XCTAssertNotNil(viewModel.recoveryNotice)

        // 이전 세대 콜백은 거절되고 새 세대 콜백만 반영됩니다.
        XCTAssertFalse(viewModel.syncPlaybackPosition(5, token: before))
        XCTAssertTrue(try viewModel.syncPlaybackPosition(43, token: XCTUnwrap(recovered)))
        XCTAssertEqual(viewModel.position, 43, accuracy: 0.001)

        viewModel.dismissRecoveryNotice()
        XCTAssertNil(viewModel.recoveryNotice)
    }

    func testSelfHealRebindAndResyncRequireCurrentToken() async throws {
        let viewModel = MediaViewModel(actions: streamingActions())
        let items = [item(id: "videoA", name: "가.mp4")]
        viewModel.open(item: items[0], in: items)
        await viewModel.loadCurrentContent()
        let token = try XCTUnwrap(viewModel.playbackToken)
        viewModel.reportDuration(100, token: token)
        viewModel.syncPlaybackPosition(10, token: token)

        // 비정상 위치는 길이 안으로 보정해 자가 복구합니다.
        XCTAssertTrue(viewModel.resyncPlayback(to: 250, reason: .outOfRangeTime, token: token))
        XCTAssertEqual(viewModel.position, 100, accuracy: 0.001)
        XCTAssertEqual(viewModel.selfHealCount, 1)
        XCTAssertEqual(viewModel.lastRecoveryReason, .outOfRangeTime)

        // 다른 세션 토큰으로는 자가 복구를 요청할 수 없습니다.
        let stale = PlaybackSessionToken(itemID: token.itemID, generation: token.generation - 1)
        XCTAssertFalse(viewModel.resyncPlayback(to: 1, reason: .restoreJump, token: stale))
        XCTAssertNil(viewModel.rebindPlayback(reason: .restoreJump, token: stale))

        // 재바인딩은 새 세대를 열고 복구 횟수를 올립니다.
        let rebound = viewModel.rebindPlayback(reason: .restoreJump, token: token)
        XCTAssertNotNil(rebound)
        XCTAssertNotEqual(rebound?.generation, token.generation)
        XCTAssertEqual(viewModel.recoveryCount, 1)
        XCTAssertEqual(viewModel.selfHealCount, 2)
        XCTAssertEqual(viewModel.lastRecoveryReason, .restoreJump)
        // 이미 지난 토큰으로는 다시 재바인딩할 수 없습니다.
        XCTAssertNil(viewModel.rebindPlayback(reason: .itemMismatch, token: token))
    }

    func testPiPSafeModePersistsInPreferences() throws {
        let suiteName = "cloudvault.tests.pipSafeMode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let first = MediaViewModel(defaults: defaults)
        XCTAssertFalse(first.preferences.pipSafeMode)
        first.setPiPSafeMode(true)
        XCTAssertTrue(first.preferences.pipSafeMode)

        let restored = MediaViewModel(defaults: defaults)
        XCTAssertTrue(restored.preferences.pipSafeMode)
        restored.setPiPSafeMode(false)
        XCTAssertFalse(MediaViewModel(defaults: defaults).preferences.pipSafeMode)
    }
}
