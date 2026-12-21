import VaultCore
import XCTest

/// 미디어 뷰어 위쪽 막대를 쓸어 숨기거나 보이는 판정을 확인합니다.
final class ViewerChromeSwipeTests: XCTestCase {
    private let portraitTop = 59.0
    private let landscapeTop = 0.0

    func testTopZoneCoversBarInPortraitAndLandscapeGenerously() {
        // 세로: 안전 영역(59) + 막대 여유(64) = 123pt
        XCTAssertEqual(ViewerChromeSwipe.topZoneHeight(safeAreaTop: portraitTop), 123)
        // 가로: 안전 영역이 0이어도 막대 주변을 넉넉히 96pt 잡습니다.
        XCTAssertEqual(ViewerChromeSwipe.topZoneHeight(safeAreaTop: landscapeTop), 96)
        XCTAssertEqual(ViewerChromeSwipe.topZoneHeight(safeAreaTop: -10), 96)
        // 숨긴 막대를 꺼내는 영역은 더 넉넉합니다(가로는 132pt, 세로는 132pt).
        XCTAssertEqual(ViewerChromeSwipe.showZoneHeight(safeAreaTop: portraitTop), 132)
        XCTAssertEqual(ViewerChromeSwipe.showZoneHeight(safeAreaTop: landscapeTop), 132)

        XCTAssertTrue(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: 0), safeAreaTop: portraitTop))
        XCTAssertTrue(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 400, y: 60), safeAreaTop: portraitTop))
        XCTAssertTrue(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: 60), safeAreaTop: landscapeTop))
        // 가로에서 막대(0~56pt 안팎) 바로 아래에서 시작해도 받습니다.
        XCTAssertTrue(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: 90), safeAreaTop: landscapeTop))
        XCTAssertFalse(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: 130), safeAreaTop: portraitTop))
        XCTAssertFalse(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: 100), safeAreaTop: landscapeTop))
        XCTAssertFalse(ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: -5), safeAreaTop: landscapeTop))

        // 숨긴 막대는 가장자리에서 더 아래까지 아래 쓸기를 받습니다.
        XCTAssertTrue(ViewerChromeSwipe.isInShowZone(start: ViewerChromeSwipePoint(x: 100, y: 120), safeAreaTop: landscapeTop))
        XCTAssertFalse(ViewerChromeSwipe.isInShowZone(start: ViewerChromeSwipePoint(x: 100, y: 140), safeAreaTop: landscapeTop))
        XCTAssertFalse(ViewerChromeSwipe.isInShowZone(start: ViewerChromeSwipePoint(x: 100, y: -1), safeAreaTop: landscapeTop))
    }

    func testAcceptStartUsesShowZoneOnlyWhenHidden() {
        let edge = ViewerChromeSwipePoint(x: 200, y: 110)
        // 가로에서 110pt는 보이는 막대 영역(96) 밖이지만 숨긴 막대를 꺼내는 영역(132) 안입니다.
        XCTAssertFalse(
            ViewerChromeSwipe.acceptsStart(start: edge, safeAreaTop: landscapeTop, isChromeHidden: false)
        )
        XCTAssertTrue(
            ViewerChromeSwipe.acceptsStart(start: edge, safeAreaTop: landscapeTop, isChromeHidden: true)
        )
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

    func testHiddenBarCanBeShownFromGenerousTopEdgeInLandscape() {
        // 가로에서 막대가 없어진 뒤 화면 맨 위 100pt 부근에서 시작한 아래 쓸기도 꺼냅니다.
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: 300, y: 110),
                translation: ViewerChromeSwipePoint(x: 6, y: 48),
                safeAreaTop: landscapeTop,
                isChromeHidden: true
            ),
            .show
        )
        // 그보다 아래(위쪽 가장자리 밖)에서 시작한 아래 쓸기는 꺼내지 않습니다.
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: 300, y: 200),
                translation: ViewerChromeSwipePoint(x: 0, y: 120),
                safeAreaTop: landscapeTop,
                isChromeHidden: true
            ),
            .none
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
        // 최소 거리(20pt)보다 짧게 쓸기
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: start,
                translation: ViewerChromeSwipePoint(x: 0, y: -19),
                safeAreaTop: landscapeTop,
                isChromeHidden: false
            ),
            .none
        )
        // 옆으로 넘기기(페이지 넘기기)와 섞인 대각선 (세로가 가로의 1.2배 이하)
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: start,
                translation: ViewerChromeSwipePoint(x: 50, y: -50),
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
                translation: ViewerChromeSwipePoint(x: 0, y: -20),
                safeAreaTop: portraitTop,
                isChromeHidden: false
            ),
            .hide
        )
        XCTAssertEqual(
            ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: 200, y: 110),
                translation: ViewerChromeSwipePoint(x: 0, y: 20),
                safeAreaTop: portraitTop,
                isChromeHidden: true
            ),
            .show
        )
        // 가로에서 100pt는 보이는 막대 영역(96) 밖입니다.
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

    func testBeginAcceptsOnlyMeaningfulVerticalDirection() {
        let zero = ViewerChromeSwipePoint(x: 0, y: 0)
        // 보이는 막대: 위로만 시작합니다.
        XCTAssertTrue(
            ViewerChromeSwipe.begins(
                translation: ViewerChromeSwipePoint(x: 0, y: -12),
                velocity: zero,
                isChromeHidden: false
            )
        )
        XCTAssertFalse(
            ViewerChromeSwipe.begins(
                translation: ViewerChromeSwipePoint(x: 0, y: 12),
                velocity: zero,
                isChromeHidden: false
            )
        )
        // 숨긴 막대: 아래로만 시작합니다.
        XCTAssertTrue(
            ViewerChromeSwipe.begins(
                translation: ViewerChromeSwipePoint(x: 2, y: 12),
                velocity: zero,
                isChromeHidden: true
            )
        )
        XCTAssertFalse(
            ViewerChromeSwipe.begins(
                translation: ViewerChromeSwipePoint(x: 2, y: -12),
                velocity: zero,
                isChromeHidden: true
            )
        )
        // 옆 쓸기(페이지 넘기기)와 짧은 옆 섞임은 시작하지 않습니다.
        XCTAssertFalse(
            ViewerChromeSwipe.begins(
                translation: ViewerChromeSwipePoint(x: 12, y: -4),
                velocity: zero,
                isChromeHidden: false
            )
        )
    }

    func testBeginFallsBackToVelocityAndRespectsDisabledStates() {
        let zero = ViewerChromeSwipePoint(x: 0, y: 0)
        // 처음 움직임이 아직 0이면 속도로 판단합니다.
        XCTAssertTrue(
            ViewerChromeSwipe.begins(
                translation: zero,
                velocity: ViewerChromeSwipePoint(x: 10, y: -400),
                isChromeHidden: false
            )
        )
        // 확대 중이거나 끈 상태에서는 시작하지 않습니다.
        XCTAssertFalse(
            ViewerChromeSwipe.begins(
                translation: ViewerChromeSwipePoint(x: 0, y: -12),
                velocity: zero,
                isChromeHidden: false,
                isZoomed: true
            )
        )
        XCTAssertFalse(
            ViewerChromeSwipe.begins(
                translation: ViewerChromeSwipePoint(x: 0, y: -12),
                velocity: zero,
                isChromeHidden: false,
                isEnabled: false
            )
        )
    }
}
