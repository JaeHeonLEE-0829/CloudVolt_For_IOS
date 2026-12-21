import VaultCore
import XCTest

/// 시험에 쓰는 화면 수치와 쓸기 호출입니다.
///
/// iPhone 세로 화면의 상태 표시줄·다이나믹 아일랜드 안전 영역 높이는 59pt, 화면 높이는 874pt이고,
/// 가로 화면은 안전 영역 위쪽이 0이고 화면 높이가 393pt입니다.
private struct SwipeScreen {
    let top: Double
    let height: Double

    static let portrait = SwipeScreen(top: 59, height: 874)
    static let landscape = SwipeScreen(top: 0, height: 393)

    func callAsFunction(
        _ startY: Double,
        dx: Double = 0,
        dy: Double,
        hidden: Bool,
        zoomed: Bool = false
    ) -> ViewerChromeSwipe {
        ViewerChromeSwipe.action(
            start: ViewerChromeSwipePoint(x: 200, y: startY),
            translation: ViewerChromeSwipePoint(x: dx, y: dy),
            safeAreaTop: top,
            screenHeight: height,
            isChromeHidden: hidden,
            isZoomed: zoomed
        )
    }

    func inTopZone(_ y: Double) -> Bool {
        ViewerChromeSwipe.isInTopZone(start: ViewerChromeSwipePoint(x: 100, y: y), safeAreaTop: top)
    }

    func inShowZone(_ y: Double) -> Bool {
        ViewerChromeSwipe.isInShowZone(
            start: ViewerChromeSwipePoint(x: 100, y: y),
            safeAreaTop: top,
            screenHeight: height
        )
    }

    func accepts(_ y: Double, hidden: Bool) -> Bool {
        ViewerChromeSwipe.acceptsStart(
            start: ViewerChromeSwipePoint(x: 200, y: y),
            safeAreaTop: top,
            screenHeight: height,
            isChromeHidden: hidden
        )
    }
}

/// 미디어 뷰어 위쪽 막대를 쓸어 숨기거나 보이는 판정을 확인합니다.
final class ViewerChromeSwipeTests: XCTestCase {
    private let portrait = SwipeScreen.portrait
    private let landscape = SwipeScreen.landscape

    func testTopZoneCoversBarInPortraitAndLandscapeGenerously() {
        // 세로: 안전 영역(59) + 막대 여유(64) = 123pt
        XCTAssertEqual(ViewerChromeSwipe.topZoneHeight(safeAreaTop: portrait.top), 123)
        // 가로: 안전 영역이 0이어도 막대 주변을 넉넉히 96pt 잡습니다.
        XCTAssertEqual(ViewerChromeSwipe.topZoneHeight(safeAreaTop: landscape.top), 96)
        XCTAssertEqual(ViewerChromeSwipe.topZoneHeight(safeAreaTop: -10), 96)

        XCTAssertTrue(portrait.inTopZone(0))
        XCTAssertTrue(portrait.inTopZone(60))
        XCTAssertTrue(landscape.inTopZone(60))
        // 가로에서 막대(0~56pt 안팎) 바로 아래에서 시작해도 받습니다.
        XCTAssertTrue(landscape.inTopZone(90))
        XCTAssertFalse(portrait.inTopZone(130))
        XCTAssertFalse(landscape.inTopZone(100))
        XCTAssertFalse(landscape.inTopZone(-5))
    }

    func testAcceptStartUsesShowZoneOnlyWhenHidden() {
        // 세로에서 300pt는 보이는 막대 영역(123) 밖이지만 숨긴 막대를 꺼내는 위쪽 절반(437) 안입니다.
        XCTAssertFalse(portrait.accepts(300, hidden: false))
        XCTAssertTrue(portrait.accepts(300, hidden: true))
        // 가로에서 110pt는 보이는 막대 영역(96) 밖이지만 숨긴 막대의 위쪽 절반(196.5) 안입니다.
        XCTAssertFalse(landscape.accepts(110, hidden: false))
        XCTAssertTrue(landscape.accepts(110, hidden: true))
        // 숨겨져 있어도 상태 표시줄과 화면 아래쪽 절반은 받지 않습니다.
        XCTAssertFalse(portrait.accepts(30, hidden: true))
        XCTAssertFalse(portrait.accepts(500, hidden: true))
    }

    func testSwipeUpOnVisibleBarHidesAndSwipeDownOnHiddenBarShows() {
        XCTAssertEqual(landscape(30, dx: 4, dy: -40, hidden: false), .hide)
        XCTAssertEqual(landscape(30, dx: -4, dy: 40, hidden: true), .show)
    }

    func testOppositeDirectionOrAlreadySetDoesNothing() {
        // 보이는 막대를 아래로 쓸거나, 숨긴 막대를 위로 쓸면 바꾸지 않습니다.
        XCTAssertEqual(landscape(30, dy: 60, hidden: false), .none)
        XCTAssertEqual(portrait(300, dy: -60, hidden: true), .none)
        XCTAssertEqual(landscape(30, dy: -60, hidden: true), .none)
        // 보이는 막대 바깥(위쪽 절반의 300pt)에서 아래로 쓸면 상단 바 동작은 하지 않습니다(동영상 닫기 몫).
        XCTAssertEqual(portrait(300, dy: 120, hidden: false), .none)
    }

    func testShortSidewaysOrLowerSwipesDoNothing() {
        // 최소 거리(20pt)보다 짧게 쓸기
        XCTAssertEqual(landscape(30, dy: -19, hidden: false), .none)
        XCTAssertEqual(portrait(300, dy: 19, hidden: true), .none)
        // 옆으로 넘기기(페이지 넘기기)와 섞인 대각선 (세로가 가로의 1.2배 이하)
        XCTAssertEqual(landscape(30, dx: 50, dy: -50, hidden: false), .none)
        XCTAssertEqual(portrait(300, dx: 120, dy: 120, hidden: true), .none)
        // 보이는 막대 영역 아래에서 시작한 위로 쓸기(동영상 쓸어 닫기 등)는 상관하지 않습니다.
        XCTAssertEqual(landscape(200, dy: -80, hidden: false), .none)
        XCTAssertEqual(portrait(500, dy: 120, hidden: true), .none)
    }

    func testZoomedPhotoDoesNotChangeChrome() {
        XCTAssertEqual(landscape(30, dy: -60, hidden: false, zoomed: true), .none)
        // 확대 중에는 화면 위쪽 절반에서 아래로 쓸어도 사진 이동에 양보합니다.
        XCTAssertEqual(portrait(300, dy: 60, hidden: true, zoomed: true), .none)
    }

    func testAtMinimumDistanceCountsAndPortraitTopZoneExtendsFarther() {
        XCTAssertEqual(portrait(100, dy: -20, hidden: false), .hide)
        XCTAssertEqual(portrait(300, dy: 20, hidden: true), .show)
        // 가로에서 100pt는 보이는 막대 영역(96) 밖입니다.
        XCTAssertEqual(landscape(100, dy: -40, hidden: false), .none)
    }

    func testBeginAcceptsOnlyMeaningfulVerticalDirection() {
        // 보이는 막대: 위로만 시작합니다.
        XCTAssertTrue(begins(x: 0, y: -12, hidden: false))
        XCTAssertFalse(begins(x: 0, y: 12, hidden: false))
        // 숨긴 막대: 아래로만 시작합니다.
        XCTAssertTrue(begins(x: 2, y: 12, hidden: true))
        XCTAssertFalse(begins(x: 2, y: -12, hidden: true))
        // 옆 쓸기(페이지 넘기기)와 짧은 옆 섞임은 시작하지 않습니다.
        XCTAssertFalse(begins(x: 12, y: -4, hidden: false))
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

    private func begins(x: Double, y: Double, hidden: Bool) -> Bool {
        ViewerChromeSwipe.begins(
            translation: ViewerChromeSwipePoint(x: x, y: y),
            velocity: ViewerChromeSwipePoint(x: 0, y: 0),
            isChromeHidden: hidden
        )
    }
}

/// 막대 위(또는 막대 주변 스트립)에 직접 붙인 DragGesture가 쓰는 판정입니다.
/// 시작점이 이미 위쪽 영역 안이므로 위치를 다시 보지 않고 방향·거리만 봅니다.
final class ViewerChromeSwipeBarTests: XCTestCase {
    func testBarSwipeHidesUpWhenVisibleAndShowsDownWhenHidden() {
        XCTAssertEqual(
            ViewerChromeSwipe.barSwipe(translation: ViewerChromeSwipePoint(x: 2, y: -24), isChromeHidden: false),
            .hide
        )
        XCTAssertEqual(
            ViewerChromeSwipe.barSwipe(translation: ViewerChromeSwipePoint(x: -3, y: 30), isChromeHidden: true),
            .show
        )
        // 이미 그 상태로 만드는 방향(보일 때 아래로, 숨겼을 때 위로)은 바꾸지 않습니다.
        XCTAssertEqual(
            ViewerChromeSwipe.barSwipe(translation: ViewerChromeSwipePoint(x: 0, y: 30), isChromeHidden: false),
            .none
        )
        XCTAssertEqual(
            ViewerChromeSwipe.barSwipe(translation: ViewerChromeSwipePoint(x: 0, y: -30), isChromeHidden: true),
            .none
        )
    }

    func testBarSwipeNeedsMinimumDistanceAndVerticalDominance() {
        // 최소 거리(20pt)보다 짧은 쓸기는 받지 않습니다.
        XCTAssertEqual(
            ViewerChromeSwipe.barSwipe(translation: ViewerChromeSwipePoint(x: 0, y: -19), isChromeHidden: false),
            .none
        )
        XCTAssertEqual(
            ViewerChromeSwipe.barSwipe(translation: ViewerChromeSwipePoint(x: 0, y: -20), isChromeHidden: false),
            .hide
        )
        // 옆으로 넘기기와 섞인 대각선은 받지 않습니다(세로가 가로의 1.2배를 넘어야 함).
        XCTAssertEqual(
            ViewerChromeSwipe.barSwipe(translation: ViewerChromeSwipePoint(x: 30, y: -30), isChromeHidden: false),
            .none
        )
        XCTAssertEqual(
            ViewerChromeSwipe.barSwipe(translation: ViewerChromeSwipePoint(x: 20, y: -25), isChromeHidden: false),
            .hide
        )
        XCTAssertEqual(
            ViewerChromeSwipe.barSwipe(translation: ViewerChromeSwipePoint(x: 40, y: 30), isChromeHidden: true),
            .none
        )
    }
}

/// 바를 숨겼을 때 화면 위쪽 절반에서 아래로 쓸어 다시 꺼내는 판정을 확인합니다.
final class ViewerChromeSwipeShowZoneTests: XCTestCase {
    private let portrait = SwipeScreen.portrait
    private let landscape = SwipeScreen.landscape

    func testShowZoneCoversUpperHalfBelowStatusBarInPortrait() {
        // 세로: 상태 표시줄(0~59) 아래부터 화면 중앙(874 / 2 = 437)까지 받습니다.
        XCTAssertEqual(ViewerChromeSwipe.showZoneTopEdge(safeAreaTop: portrait.top), 59)
        XCTAssertEqual(ViewerChromeSwipe.showZoneBottomEdge(safeAreaTop: portrait.top, screenHeight: portrait.height), 437)
        XCTAssertTrue(portrait.inShowZone(60))
        XCTAssertTrue(portrait.inShowZone(300))
        XCTAssertTrue(portrait.inShowZone(437))
        // 상태 표시줄과 맨 위 끝은 알림 센터가 가져가지 않도록 비워 둡니다.
        XCTAssertFalse(portrait.inShowZone(59))
        XCTAssertFalse(portrait.inShowZone(30))
        XCTAssertFalse(portrait.inShowZone(0))
        // 화면 중앙보다 아래는 받지 않습니다.
        XCTAssertFalse(portrait.inShowZone(438))
        XCTAssertFalse(portrait.inShowZone(700))
    }

    func testShowZoneCoversUpperHalfBelowStatusBarInLandscape() {
        // 가로: 안전 영역이 0이어도 맨 위 24pt는 비우고 화면 중앙(393 / 2 = 196.5)까지 받습니다.
        XCTAssertEqual(ViewerChromeSwipe.showZoneTopEdge(safeAreaTop: landscape.top), 24)
        XCTAssertEqual(ViewerChromeSwipe.showZoneTopEdge(safeAreaTop: -10), 24)
        XCTAssertEqual(ViewerChromeSwipe.showZoneBottomEdge(safeAreaTop: landscape.top, screenHeight: landscape.height), 196.5)
        XCTAssertTrue(landscape.inShowZone(25))
        XCTAssertTrue(landscape.inShowZone(110))
        XCTAssertTrue(landscape.inShowZone(196.5))
        XCTAssertFalse(landscape.inShowZone(24))
        XCTAssertFalse(landscape.inShowZone(10))
        XCTAssertFalse(landscape.inShowZone(197))
        XCTAssertFalse(landscape.inShowZone(-1))
    }

    func testShowZoneFallsBackToEdgeZoneWhenScreenHeightUnknown() {
        // 화면 높이를 모르면(0) 예전처럼 위쪽 가장자리 기준 max(안전 영역 + 64, 132)으로 좁혀 잡습니다.
        XCTAssertEqual(ViewerChromeSwipe.showZoneBottomEdge(safeAreaTop: portrait.top, screenHeight: 0), 132)
        XCTAssertEqual(ViewerChromeSwipe.showZoneBottomEdge(safeAreaTop: landscape.top, screenHeight: -1), 132)
        XCTAssertTrue(inShowZone(120, top: landscape.top, height: 0))
        XCTAssertFalse(inShowZone(140, top: landscape.top, height: 0))
        // 아주 짧은 화면에서는 위쪽 경계보다 아래쪽 경계가 내려가지 않게 막습니다.
        XCTAssertEqual(ViewerChromeSwipe.showZoneBottomEdge(safeAreaTop: portrait.top, screenHeight: 80), 59)
        XCTAssertFalse(inShowZone(70, top: portrait.top, height: 80))
    }

    func testHiddenBarShowsFromAnywhereInUpperHalfEvenWithLongSwipe() {
        // 화면 중앙 위쪽(300pt)에서 시작한 아래 쓸기는 100pt를 넘게 쓸어도 동영상 닫기가 아니라
        // 위쪽 막대를 꺼냅니다.
        XCTAssertEqual(portrait(300, dy: 160, hidden: true), .show)
        XCTAssertEqual(portrait(60, dx: 6, dy: 48, hidden: true), .show)
        // 화면 중앙 경계(437pt)에서 시작해도 꺼냅니다.
        XCTAssertEqual(portrait(437, dy: 40, hidden: true), .show)
        // 가로에서도 위쪽 절반(24~196.5pt) 아무 데서나 꺼냅니다.
        XCTAssertEqual(landscape(150, dx: 10, dy: 120, hidden: true), .show)
        XCTAssertEqual(landscape(196, dy: 30, hidden: true), .show)
    }

    func testHiddenBarIgnoresStatusBarAndLowerHalfStarts() {
        // 상태 표시줄 영역(세로 0~59pt)에서 시작한 아래 쓸기는 알림 센터에 맡기고 받지 않습니다.
        XCTAssertEqual(portrait(30, dy: 160, hidden: true), .none)
        XCTAssertEqual(portrait(59, dy: 160, hidden: true), .none)
        // 화면 아래쪽 절반(437pt 아래)에서 시작한 아래 쓸기는 위쪽 막대를 꺼내지 않습니다.
        XCTAssertEqual(portrait(438, dy: 160, hidden: true), .none)
        XCTAssertEqual(portrait(600, dy: 160, hidden: true), .none)
        // 가로에서도 맨 위 24pt와 화면 중앙 아래는 받지 않습니다.
        XCTAssertEqual(landscape(20, dy: 80, hidden: true), .none)
        XCTAssertEqual(landscape(250, dy: 120, hidden: true), .none)
    }

    private func inShowZone(_ y: Double, top: Double, height: Double) -> Bool {
        ViewerChromeSwipe.isInShowZone(
            start: ViewerChromeSwipePoint(x: 100, y: y),
            safeAreaTop: top,
            screenHeight: height
        )
    }
}
