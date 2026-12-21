import VaultCore
import XCTest

/// 미디어 뷰어 위쪽 막대를 쓸어 숨기거나 보이는 판정을 확인합니다.
final class ViewerChromeSwipeTests: XCTestCase {
    private let portraitTop = 59.0
    private let landscapeTop = 0.0

    func testTopZoneCoversBarInPortraitAndLandscape() {
        // 세로: 안전 영역(59) + 막대 여유(64) = 123pt
        XCTAssertEqual(ViewerChromeSwipe.topZoneHeight(safeAreaTop: portraitTop), 123)
        // 가로: 안전 영역이 없어 64pt
        XCTAssertEqual(ViewerChromeSwipe.topZoneHeight(safeAreaTop: landscapeTop), 64)
        XCTAssertEqual(ViewerChromeSwipe.topZoneHeight(safeAreaTop: -10), 64)

        XCTAssertTrue(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: 0), safeAreaTop: portraitTop))
        XCTAssertTrue(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 400, y: 60), safeAreaTop: portraitTop))
        XCTAssertTrue(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: 60), safeAreaTop: landscapeTop))
        XCTAssertFalse(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: 130), safeAreaTop: portraitTop))
        XCTAssertFalse(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: 80), safeAreaTop: landscapeTop))
        XCTAssertFalse(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: -5), safeAreaTop: landscapeTop))
    }

    func testSwipeUpOnVisibleBarHidesAndSwipeDownOnHiddenBarShows() {
        let start = ViewerChromeSwipePoint(x: 200, y: 30)
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: start,
                translation: ViewerChromeSwipePoint(x: 4, y: -40),
                safeAreaTop: landscapeTop,
                isChromeHidden: false
            ),
            .hide
        )
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: start,
                translation: ViewerChromeSwipePoint(x: -4, y: 40),
                safeAreaTop: landscapeTop,
                isChromeHidden: true
            ),
            .show
        )
    }

    func testOppositeDirectionOrAlreadySetDoesNothing() {
        let start = ViewerChromeSwipePoint(x: 200, y: 30)
        // 보이는 막대를 아래로 쓸거나, 숨긴 막대를 위로 쓸면 바꾸지 않습니다.
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: start,
                translation: ViewerChromeSwipePoint(x: 0, y: 60),
                safeAreaTop: landscapeTop,
                isChromeHidden: false
            ),
            .none
        )
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: start,
                translation: ViewerChromeSwipePoint(x: 0, y: -60),
                safeAreaTop: landscapeTop,
                isChromeHidden: true
            ),
            .none
        )
    }

    func testShortSidewaysOrLowerSwipesDoNothing() {
        let start = ViewerChromeSwipePoint(x: 200, y: 30)
        // 짧게 쓸기
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: start,
                translation: ViewerChromeSwipePoint(x: 0, y: -23),
                safeAreaTop: landscapeTop,
                isChromeHidden: false
            ),
            .none
        )
        // 옆으로 넘기기(페이지 넘기기)와 섞인 대각선
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: start,
                translation: ViewerChromeSwipePoint(x: 120, y: -50),
                safeAreaTop: landscapeTop,
                isChromeHidden: false
            ),
            .none
        )
        // 막대 영역 아래에서 시작한 쓸기(동영상 쓸어 닫기 등)는 상관하지 않습니다.
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: 200, y: 200),
                translation: ViewerChromeSwipePoint(x: 0, y: -80),
                safeAreaTop: landscapeTop,
                isChromeHidden: false
            ),
            .none
        )
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: 200, y: 200),
                translation: ViewerChromeSwipePoint(x: 0, y: 120),
                safeAreaTop: portraitTop,
                isChromeHidden: true
            ),
            .none
        )
    }

    func testZoomedPhotoDoesNotChangeChrome() {
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: 200, y: 30),
                translation: ViewerChromeSwipePoint(x: 0, y: -60),
                safeAreaTop: landscapeTop,
                isChromeHidden: false,
                isZoomed: true
            ),
            .none
        )
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: 200, y: 30),
                translation: ViewerChromeSwipePoint(x: 0, y: 60),
                safeAreaTop: landscapeTop,
                isChromeHidden: true,
                isZoomed: true
            ),
            .none
        )
    }

    func testAtMinimumDistanceCountsAndPortraitTopZoneExtendsFarther() {
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: 200, y: 100),
                translation: ViewerChromeSwipePoint(x: 0, y: -24),
                safeAreaTop: portraitTop,
                isChromeHidden: false
            ),
            .hide
        )
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: 200, y: 110),
                translation: ViewerChromeSwipePoint(x: 0, y: 24),
                safeAreaTop: portraitTop,
                isChromeHidden: true
            ),
            .show
        )
        // 가로에서는 같은 높이가 막대 영역 밖입니다.
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: 200, y: 100),
                translation: ViewerChromeSwipePoint(x: 0, y: -40),
                safeAreaTop: landscapeTop,
                isChromeHidden: false
            ),
            .none
        )
    }
}
