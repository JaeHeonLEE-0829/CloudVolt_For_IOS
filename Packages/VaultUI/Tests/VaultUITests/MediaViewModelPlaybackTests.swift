import Foundation
import VaultCore
import VaultUI
import XCTest

/// 실제 플레이어·어댑터와 맞닿는 `MediaViewModel` 경계 테스트입니다.
@MainActor
final class MediaViewModelPlaybackTests: XCTestCase {
    private func item(id: String, name: String) -> VaultBrowserItem {
        VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: false,
            size: 1_000,
            path: "/\(name)"
        )
    }

    private var siblings: [VaultBrowserItem] {
        [
            item(id: "video", name: "기록 영상.mp4"),
            item(id: "text", name: "메모.txt"),
        ]
    }

    func testAdapterUserErrorMessageIsShownAsIs() async {
        let actions = MediaActions(
            loadText: { _ in throw MediaActionUserError(message: "안내 문구") }
        )
        let viewModel = MediaViewModel(actions: actions)
        let items = siblings
        viewModel.open(item: items[1], in: items)
        await viewModel.loadCurrentContent()

        XCTAssertEqual(viewModel.errorMessage, "안내 문구")
    }

    func testStreamPlaybackFollowsPlayerPosition() async {
        let actions = MediaActions(
            streamURL: { _ in URL(string: "http://127.0.0.1:1/video.mp4") }
        )
        let viewModel = MediaViewModel(actions: actions)
        let items = siblings
        viewModel.open(item: items[0], in: items)
        await viewModel.loadCurrentContent()
        XCTAssertNotNil(viewModel.currentStreamURL)
        viewModel.duration = 100
        viewModel.togglePlay()

        // 스트리밍 URL이 있으면 목 타이머는 위치를 움직이지 않습니다.
        viewModel.tick(elapsed: 10)
        XCTAssertEqual(viewModel.position, 0, accuracy: 0.001)

        // 플레이어가 알려 준 위치는 사용자의 시크로 세지 않습니다.
        viewModel.syncPlaybackPosition(42)
        XCTAssertEqual(viewModel.position, 42, accuracy: 0.001)
        XCTAssertEqual(viewModel.seekCount, 0)
        XCTAssertTrue(viewModel.isPlaying)

        // 끝에 닿으면 위치를 끝으로 맞추고 재생을 멈춥니다.
        viewModel.syncPlaybackPosition(99.9)
        XCTAssertEqual(viewModel.position, 100, accuracy: 0.001)
        XCTAssertFalse(viewModel.isPlaying)
    }

    func testEndBehaviorRepeatsOrPlaysNextVideo() {
        let items = [
            item(id: "a", name: "가.mp4"),
            item(id: "photo", name: "나.jpg"),
            item(id: "b", name: "다.mkv"),
        ]
        let viewModel = MediaViewModel()
        viewModel.setEndBehavior(.repeatOne)
        viewModel.open(item: items[0], in: items)
        viewModel.duration = 100
        viewModel.togglePlay()
        viewModel.syncPlaybackPosition(100)
        // 처음으로 돌아가 계속 재생하고, 플레이어가 따라 옮기도록 시크로 셉니다.
        XCTAssertEqual(viewModel.position, 0, accuracy: 0.001)
        XCTAssertEqual(viewModel.seekCount, 1)
        XCTAssertTrue(viewModel.isPlaying)

        viewModel.setEndBehavior(.playNext)
        viewModel.syncPlaybackPosition(100)
        // 사진은 건너뛰고 다음 동영상으로 갑니다.
        XCTAssertEqual(viewModel.currentItem?.id, "b")

        // 마지막 동영상에서는 멈춥니다.
        viewModel.duration = 50
        viewModel.togglePlay()
        viewModel.syncPlaybackPosition(50)
        XCTAssertEqual(viewModel.currentItem?.id, "b")
        XCTAssertFalse(viewModel.isPlaying)
    }

    func testMinimizeKeepsVideoUntilClosed() {
        let items = [item(id: "a", name: "가.mp4"), item(id: "photo", name: "나.jpg")]
        let viewModel = MediaViewModel()
        viewModel.open(item: items[0], in: items)
        XCTAssertTrue(viewModel.opensOnVideo)
        viewModel.minimize()
        // 뷰어는 닫아 달라고 하되 동영상은 남깁니다.
        XCTAssertTrue(viewModel.isMiniPlayer)
        XCTAssertEqual(viewModel.closeRequestCount, 1)
        XCTAssertEqual(viewModel.currentItem?.id, "a")

        // 이전 뷰어가 다 닫히기 전에는 새로 열 수 없어 받지 않습니다.
        viewModel.expand()
        XCTAssertTrue(viewModel.isMiniPlayer)
        viewModel.viewerDidDismiss()
        XCTAssertEqual(viewModel.currentItem?.id, "a")
        viewModel.expand()
        XCTAssertFalse(viewModel.isMiniPlayer)
        XCTAssertEqual(viewModel.expandRequestCount, 1)

        // 사진은 작은 화면으로 내리지 않고 닫기만 합니다.
        viewModel.open(item: items[1], in: items)
        viewModel.minimize()
        XCTAssertFalse(viewModel.isMiniPlayer)

        viewModel.open(item: items[0], in: items)
        viewModel.minimize()
        viewModel.close()
        XCTAssertFalse(viewModel.isMiniPlayer)
        XCTAssertNil(viewModel.currentItem)
    }

    func testSwipeClosesOnlyDownwardOrFromLeftEdge() {
        let middle = CGPoint(x: 200, y: 300)
        XCTAssertTrue(PlayerGestures.closes(start: middle, translation: CGPoint(x: 20, y: 160)))
        // 짧게 쓸거나, 옆으로 넘기는 것(페이지 넘기기)은 닫지 않습니다.
        XCTAssertFalse(PlayerGestures.closes(start: middle, translation: CGPoint(x: 0, y: 60)))
        XCTAssertFalse(PlayerGestures.closes(start: middle, translation: CGPoint(x: 180, y: 10)))
        XCTAssertFalse(PlayerGestures.closes(start: middle, translation: CGPoint(x: 150, y: 160)))
        XCTAssertTrue(PlayerGestures.closes(start: CGPoint(x: 10, y: 300), translation: CGPoint(x: 180, y: 10)))
        // 화면 맨 위 영역에서 시작한 아래로 쓸기는 위쪽 막대를 꺼내는 데 쓰고 닫지 않습니다.
        XCTAssertFalse(
            PlayerGestures.closes(
                start: CGPoint(x: 200, y: 30),
                translation: CGPoint(x: 0, y: 160),
                safeAreaTop: 0
            )
        )
        XCTAssertFalse(
            PlayerGestures.closes(
                start: CGPoint(x: 200, y: 120),
                translation: CGPoint(x: 0, y: 160),
                safeAreaTop: 59
            )
        )
        XCTAssertTrue(
            PlayerGestures.closes(
                start: CGPoint(x: 200, y: 200),
                translation: CGPoint(x: 0, y: 160),
                safeAreaTop: 59
            )
        )
        // 왼쪽 가장자리에서 옆으로 쓸기는 위쪽에서 시작해도 닫습니다.
        XCTAssertTrue(
            PlayerGestures.closes(
                start: CGPoint(x: 10, y: 30),
                translation: CGPoint(x: 180, y: 10),
                safeAreaTop: 0
            )
        )
    }

    func testSwipeDownWhileChromeHiddenShowsChromeInsteadOfClosing() {
        // 바가 숨겨져 있을 때는 화면 위쪽 절반(세로 874의 437pt까지)에서 시작한 아래 쓸기가
        // 위쪽 막대 꺼내기(.show)에 양보하고 동영상을 닫지 않습니다.
        XCTAssertFalse(closes(y: 300, top: 59, height: 874, dy: 160, hidden: true))
        XCTAssertFalse(closes(y: 60, top: 59, height: 874, dy: 160, hidden: true))
        // 같은 위치라도 바가 보일 때는 기존처럼 닫습니다.
        XCTAssertTrue(closes(y: 300, top: 59, height: 874, dy: 160, hidden: false))
        // 바가 숨겨져 있어도 화면 아래쪽 절반(438pt)에서 시작하면 닫습니다.
        XCTAssertTrue(closes(y: 600, top: 59, height: 874, dy: 160, hidden: true))
        XCTAssertTrue(closes(y: 438, top: 59, height: 874, dy: 160, hidden: true))
        // 상태 표시줄 영역은 위쪽 막대 영역이라 어느 상태에서도 닫지 않습니다.
        XCTAssertFalse(closes(y: 30, top: 59, height: 874, dy: 160, hidden: true))
        // 가로(안전 영역 0, 높이 393): 숨겨져 있으면 위쪽 절반(24~196.5pt)의 아래 쓸기는 닫지 않습니다.
        XCTAssertFalse(closes(y: 150, top: 0, height: 393, dy: 120, hidden: true))
        XCTAssertTrue(closes(y: 250, top: 0, height: 393, dy: 120, hidden: true))
        // 가로에서 맨 위 24pt는 위쪽 막대 영역과 함께 비워 둡니다.
        XCTAssertFalse(closes(y: 20, top: 0, height: 393, dy: 120, hidden: true))
        // 바가 숨겨져 있어도 왼쪽 가장자리에서 옆으로 쓸어 닫기는 그대로 동작합니다.
        XCTAssertTrue(
            PlayerGestures.closes(
                start: CGPoint(x: 10, y: 150),
                translation: CGPoint(x: 180, y: 10),
                safeAreaTop: 0,
                screenHeight: 393,
                isChromeHidden: true
            )
        )
    }

    private func closes(y: CGFloat, top: CGFloat, height: CGFloat, dy: CGFloat, hidden: Bool) -> Bool {
        PlayerGestures.closes(
            start: CGPoint(x: 200, y: y),
            translation: CGPoint(x: 0, y: dy),
            safeAreaTop: top,
            screenHeight: height,
            isChromeHidden: hidden
        )
    }

    func testPhotoZoomStateResetsWhenItemChanges() {
        let items = [item(id: "photo1", name: "가.jpg"), item(id: "photo2", name: "나.jpg")]
        let viewModel = MediaViewModel()
        viewModel.open(item: items[0], in: items)
        viewModel.setPhotoZoomed(true)
        XCTAssertTrue(viewModel.isPhotoZoomed)
        // 다른 사진으로 넘어가거나 뷰어를 닫으면 확대 상태를 풉니다.
        viewModel.goTo(itemID: "photo2")
        XCTAssertFalse(viewModel.isPhotoZoomed)
        viewModel.setPhotoZoomed(true)
        viewModel.close()
        XCTAssertFalse(viewModel.isPhotoZoomed)
    }

    func testPlaybackFailureStopsAndShowsError() {
        let viewModel = MediaViewModel()
        let items = siblings
        viewModel.open(item: items[0], in: items)
        viewModel.togglePlay()
        XCTAssertTrue(viewModel.isPlaying)

        viewModel.reportPlaybackFailure(errorDomain: "NSURLErrorDomain", errorCode: -1_004)
        XCTAssertFalse(viewModel.isPlaying)
        XCTAssertNotNil(viewModel.errorMessage)
    }
}
