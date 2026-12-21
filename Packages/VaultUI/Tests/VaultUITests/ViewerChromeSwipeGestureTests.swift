import CoreGraphics
@testable import VaultUI
import XCTest

/// 위쪽 막대 쓸기 제스처가 받아들이는 시작점과 시작 방향을 확인합니다.
@MainActor
final class ViewerChromeSwipeGestureTests: XCTestCase {
    private typealias Coordinator = ChromeSwipeGesture.Coordinator

    func testAcceptsStartOnlyInTopZoneOfCurrentState() {
        // 가로(안전 영역 0): 보이는 막대는 96pt까지, 숨긴 막대는 132pt까지 받습니다.
        XCTAssertTrue(Coordinator.accepts(point: CGPoint(x: 200, y: 40), safeAreaTop: 0, isChromeHidden: false))
        XCTAssertTrue(Coordinator.accepts(point: CGPoint(x: 200, y: 90), safeAreaTop: 0, isChromeHidden: false))
        XCTAssertFalse(Coordinator.accepts(point: CGPoint(x: 200, y: 110), safeAreaTop: 0, isChromeHidden: false))
        XCTAssertTrue(Coordinator.accepts(point: CGPoint(x: 200, y: 110), safeAreaTop: 0, isChromeHidden: true))
        XCTAssertFalse(Coordinator.accepts(point: CGPoint(x: 200, y: 150), safeAreaTop: 0, isChromeHidden: true))
        // 세로(안전 영역 59): 123pt까지 받습니다.
        XCTAssertTrue(Coordinator.accepts(point: CGPoint(x: 200, y: 100), safeAreaTop: 59, isChromeHidden: false))
        XCTAssertFalse(Coordinator.accepts(point: CGPoint(x: 200, y: 130), safeAreaTop: 59, isChromeHidden: false))
        // 꺼져 있거나 확대 중이면 받지 않습니다.
        XCTAssertFalse(
            Coordinator.accepts(
                point: CGPoint(x: 200, y: 30), safeAreaTop: 59, isChromeHidden: false, isEnabled: false
            )
        )
        XCTAssertFalse(
            Coordinator.accepts(
                point: CGPoint(x: 200, y: 30), safeAreaTop: 59, isChromeHidden: false, isZoomed: true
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
}
