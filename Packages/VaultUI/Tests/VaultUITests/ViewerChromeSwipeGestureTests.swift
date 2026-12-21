import CoreGraphics
import UIKit
@testable import VaultUI
import XCTest

/// 위쪽 막대 쓸기 제스처가 받아들이는 시작점과 시작 방향을 확인합니다.
@MainActor
final class ViewerChromeSwipeGestureTests: XCTestCase {
    private typealias Coordinator = ViewerChromeSwipeProbe.Coordinator
    private let portraitTop: CGFloat = 59
    private let portraitHeight: CGFloat = 874
    private let landscapeTop: CGFloat = 0
    private let landscapeHeight: CGFloat = 393

    func testAcceptsStartOnlyInTopZoneOfCurrentState() {
        // 가로(안전 영역 0, 높이 393): 보이는 막대는 100pt까지 받습니다.
        XCTAssertTrue(accepts(y: 40, top: landscapeTop, height: landscapeHeight, hidden: false))
        XCTAssertTrue(accepts(y: 90, top: landscapeTop, height: landscapeHeight, hidden: false))
        XCTAssertTrue(accepts(y: 100, top: landscapeTop, height: landscapeHeight, hidden: false))
        XCTAssertFalse(accepts(y: 101, top: landscapeTop, height: landscapeHeight, hidden: false))
        // 숨긴 막대는 맨 위 24pt를 비우고 화면 위쪽 절반(196.5pt)까지 받습니다.
        XCTAssertFalse(accepts(y: 10, top: landscapeTop, height: landscapeHeight, hidden: true))
        XCTAssertFalse(accepts(y: 24, top: landscapeTop, height: landscapeHeight, hidden: true))
        XCTAssertTrue(accepts(y: 110, top: landscapeTop, height: landscapeHeight, hidden: true))
        XCTAssertTrue(accepts(y: 150, top: landscapeTop, height: landscapeHeight, hidden: true))
        XCTAssertTrue(accepts(y: 196, top: landscapeTop, height: landscapeHeight, hidden: true))
        XCTAssertFalse(accepts(y: 197, top: landscapeTop, height: landscapeHeight, hidden: true))
        // 세로(안전 영역 59, 높이 874): 보이는 막대는 159pt(상태 표시줄 아래 ~ 상단 160pt 안팎)까지 받습니다.
        XCTAssertTrue(accepts(y: 100, top: portraitTop, height: portraitHeight, hidden: false))
        XCTAssertTrue(accepts(y: 130, top: portraitTop, height: portraitHeight, hidden: false))
        XCTAssertTrue(accepts(y: 159, top: portraitTop, height: portraitHeight, hidden: false))
        XCTAssertFalse(accepts(y: 160, top: portraitTop, height: portraitHeight, hidden: false))
        // 숨긴 막대는 상태 표시줄(59pt) 아래부터 화면 중앙(437pt)까지 받습니다.
        XCTAssertFalse(accepts(y: 40, top: portraitTop, height: portraitHeight, hidden: true))
        XCTAssertFalse(accepts(y: 59, top: portraitTop, height: portraitHeight, hidden: true))
        XCTAssertTrue(accepts(y: 60, top: portraitTop, height: portraitHeight, hidden: true))
        XCTAssertTrue(accepts(y: 300, top: portraitTop, height: portraitHeight, hidden: true))
        XCTAssertTrue(accepts(y: 437, top: portraitTop, height: portraitHeight, hidden: true))
        XCTAssertFalse(accepts(y: 438, top: portraitTop, height: portraitHeight, hidden: true))
        XCTAssertFalse(accepts(y: 600, top: portraitTop, height: portraitHeight, hidden: true))
        // 꺼져 있거나 확대 중이면 받지 않습니다.
        XCTAssertFalse(
            Coordinator.accepts(
                point: CGPoint(x: 200, y: 30),
                safeAreaTop: portraitTop,
                screenHeight: portraitHeight,
                isChromeHidden: false,
                isEnabled: false
            )
        )
        XCTAssertFalse(
            Coordinator.accepts(
                point: CGPoint(x: 200, y: 30),
                safeAreaTop: portraitTop,
                screenHeight: portraitHeight,
                isChromeHidden: false,
                isZoomed: true
            )
        )
        XCTAssertFalse(
            Coordinator.accepts(
                point: CGPoint(x: 200, y: 300),
                safeAreaTop: portraitTop,
                screenHeight: portraitHeight,
                isChromeHidden: true,
                isZoomed: true
            )
        )
    }

    func testAllowsBeginOnlyForMeaningfulVerticalDirection() {
        let zero = CGPoint.zero
        XCTAssertTrue(
            Coordinator.allowsBegin(
                translation: CGPoint(x: 0, y: -12), velocity: zero, isChromeHidden: false
            )
        )
        XCTAssertFalse(
            Coordinator.allowsBegin(
                translation: CGPoint(x: 0, y: 12), velocity: zero, isChromeHidden: false
            )
        )
        XCTAssertTrue(
            Coordinator.allowsBegin(
                translation: CGPoint(x: 2, y: 12), velocity: zero, isChromeHidden: true
            )
        )
        XCTAssertFalse(
            Coordinator.allowsBegin(
                translation: CGPoint(x: 2, y: -12), velocity: zero, isChromeHidden: true
            )
        )
        XCTAssertFalse(
            Coordinator.allowsBegin(
                translation: CGPoint(x: 12, y: -4), velocity: zero, isChromeHidden: false
            )
        )
        XCTAssertFalse(
            Coordinator.allowsBegin(
                translation: CGPoint(x: 0, y: -12),
                velocity: zero,
                isChromeHidden: false,
                isZoomed: true
            )
        )
    }

    func testAllowsBeginForDiagonalSwipes() {
        let zero = CGPoint.zero
        // 세로가 가로의 0.65배 이상이면 대각선이어도 시작해 페이지 넘기기에 뺏기지 않습니다.
        XCTAssertTrue(
            Coordinator.allowsBegin(
                translation: CGPoint(x: 30, y: -30), velocity: zero, isChromeHidden: false
            )
        )
        XCTAssertTrue(
            Coordinator.allowsBegin(
                translation: CGPoint(x: -15, y: -12), velocity: zero, isChromeHidden: false
            )
        )
        XCTAssertTrue(
            Coordinator.allowsBegin(
                translation: CGPoint(x: 30, y: 30), velocity: zero, isChromeHidden: true
            )
        )
        // 세로가 가로의 0.65배가 안 되면 페이지 넘기기에 양보합니다.
        XCTAssertFalse(
            Coordinator.allowsBegin(
                translation: CGPoint(x: 20, y: -12), velocity: zero, isChromeHidden: false
            )
        )
        XCTAssertFalse(
            Coordinator.allowsBegin(
                translation: CGPoint(x: 30, y: 15), velocity: zero, isChromeHidden: true
            )
        )
    }

    func testDeferredScrollViewsExcludeZoomingImageScrollView() {
        // TabView 페이지 넘김 스크롤 뷰는 바 쓸기가 실패할 때까지 기다리게 묶고,
        // 확대한 사진을 옮기는 ZoomingImageScrollView는 사진 이동에 맡깁니다.
        let pager = UIScrollView()
        let zooming = ZoomingImageScrollView()
        pager.addSubview(zooming)
        let deferred = Coordinator.deferredScrollViews(in: pager)
        XCTAssertTrue(deferred.contains { $0 === pager })
        XCTAssertFalse(deferred.contains { $0 === zooming })
    }

    private func accepts(y: CGFloat, top: CGFloat, height: CGFloat, hidden: Bool) -> Bool {
        Coordinator.accepts(
            point: CGPoint(x: 200, y: y),
            safeAreaTop: top,
            screenHeight: height,
            isChromeHidden: hidden
        )
    }
}
