import Foundation
import VaultCore
@testable import VaultUI
import XCTest

private actor OpenCounter {
    private(set) var count = 0

    func add() {
        count += 1
    }
}

/// 작은 화면·PiP로 오갈 때 보던 영상과 재생 상태가 그대로인지 확인합니다(docs/VIDEO_PIP_CHECKLIST.md).
@MainActor
final class MediaViewModelPiPTests: XCTestCase {
    private let items = ["a", "b", "c"].map {
        VaultBrowserItem(id: $0, name: "\($0).mp4", isDirectory: false, size: 1_000, path: "/\($0).mp4")
    }

    func testVideoEndingInMiniPlayerDoesNotMoveToNextVideo() {
        let viewModel = MediaViewModel()
        viewModel.setEndBehavior(.playNext)
        viewModel.open(item: items[0], in: items)
        viewModel.duration = 13
        viewModel.togglePlay()
        viewModel.minimize()
        viewModel.syncPlaybackPosition(13)
        XCTAssertEqual(viewModel.currentItem?.id, "a")
        XCTAssertFalse(viewModel.isPlaying)

        // 크게 볼 때는 고른 대로 다음 영상으로 넘어가고, 앞 영상의 위치를 물려받지 않습니다.
        viewModel.viewerDidDismiss()
        viewModel.expand()
        viewModel.togglePlay()
        viewModel.syncPlaybackPosition(13)
        XCTAssertEqual(viewModel.currentItem?.id, "b")
        XCTAssertEqual(viewModel.position, 0, accuracy: 0.001)
    }

    func testBackgroundPictureInPictureSettingPersistsAndReachesPlayer() throws {
        let suiteName = "cloudvault.tests.backgroundPiP.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = MediaViewModel(defaults: defaults)
        XCTAssertTrue(first.preferences.backgroundPictureInPicture)
        XCTAssertTrue(first.streamPlayer.startsPictureInPictureAutomatically)
        first.setEndBehavior(.playNext)
        first.setBackgroundPictureInPicture(false)
        XCTAssertFalse(first.streamPlayer.startsPictureInPictureAutomatically)

        let restored = MediaViewModel(defaults: defaults)
        XCTAssertFalse(restored.preferences.backgroundPictureInPicture)
        XCTAssertFalse(restored.streamPlayer.startsPictureInPictureAutomatically)
        XCTAssertEqual(restored.preferences.endBehavior, .playNext)
    }

    func testPagerSelectionNeedsUserSwipeToNeighbor() {
        let viewModel = MediaViewModel()
        viewModel.open(item: items[0], in: items)
        XCTAssertFalse(viewModel.pagerDidSelect(itemID: "b", isUserSwipe: false))
        XCTAssertFalse(viewModel.pagerDidSelect(itemID: "c", isUserSwipe: true))
        XCTAssertEqual(viewModel.currentItem?.id, "a")
        XCTAssertTrue(viewModel.pagerDidSelect(itemID: "b", isUserSwipe: true))
        viewModel.minimize()
        XCTAssertFalse(viewModel.pagerDidSelect(itemID: "a", isUserSwipe: true))
        XCTAssertEqual(viewModel.currentItem?.id, "b")
    }

    func testMiniAndExpandCyclesKeepStreamPositionAndPause() async {
        let counter = OpenCounter()
        let actions = MediaActions(streamURL: { _ in
            await counter.add()
            return URL(string: "http://127.0.0.1:1/video.mp4")
        })
        let viewModel = MediaViewModel(actions: actions)
        viewModel.open(item: items[0], in: items)
        await viewModel.loadCurrentContent()
        viewModel.duration = 100
        viewModel.startPlaybackOnce()
        XCTAssertTrue(viewModel.isPlaying)
        viewModel.syncPlaybackPosition(42)
        viewModel.syncPlaying(false)

        for _ in 0 ..< 5 {
            viewModel.minimize()
            viewModel.startPlaybackOnce()
            viewModel.viewerDidDismiss()
            viewModel.expand()
            await viewModel.loadCurrentContent(reopensStream: false)
            viewModel.startPlaybackOnce()
        }
        let openCount = await counter.count
        XCTAssertEqual(openCount, 1)
        XCTAssertEqual(viewModel.currentItem?.id, "a")
        XCTAssertEqual(viewModel.position, 42, accuracy: 0.001)
        XCTAssertFalse(viewModel.isPlaying)
    }
}
