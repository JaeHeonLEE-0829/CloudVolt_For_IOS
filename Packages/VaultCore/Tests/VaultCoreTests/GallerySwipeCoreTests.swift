import Foundation
@testable import VaultCore
import XCTest

// swiftlint:disable type_body_length
/// 갤러리 페이지 쓸기 판정·선택 값 문·재생 시작 재시도와, 작은 화면(PiP)·뷰어 반복 전환에서
/// 다른 영상으로 넘어가지 않는지 검증하는 시험입니다.
final class GallerySwipeCoreTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 10_000)

    // MARK: - 쓸기 방향 판정

    func testSlowDragPastThresholdSelectsDirection() {
        let width = 390.0
        // 페이지 폭의 25%를 왼쪽으로 끌면 다음 페이지입니다.
        XCTAssertEqual(
            GallerySwipeDetector.direction(
                translation: ViewerChromeSwipePoint(x: -110, y: 12),
                pageWidth: width
            ),
            .next
        )
        // 오른쪽으로 끌면 이전 페이지입니다.
        XCTAssertEqual(
            GallerySwipeDetector.direction(
                translation: ViewerChromeSwipePoint(x: 110, y: -8),
                pageWidth: width
            ),
            .previous
        )
    }

    func testShortFlickUsesVelocityWhenTranslationIsSmall() {
        // 페이지 폭의 20%도 안 움직였지만 가로로 빠르게 밀어 넘겼습니다.
        XCTAssertEqual(
            GallerySwipeDetector.direction(
                translation: ViewerChromeSwipePoint(x: -30, y: 2),
                velocity: ViewerChromeSwipePoint(x: -900, y: 20),
                pageWidth: 390
            ),
            .next
        )
        // 거의 움직이지 않았고 속도도 느리면 쓸게 아닙니다.
        XCTAssertNil(
            GallerySwipeDetector.direction(
                translation: ViewerChromeSwipePoint(x: -20, y: 4),
                velocity: ViewerChromeSwipePoint(x: -120, y: 10),
                pageWidth: 390
            )
        )
    }

    func testVerticalDiagonalAndUnknownWidthAreNotPageSwipes() {
        let width = 390.0
        // 아래로 내리는 쓸기(작은 화면으로 내리기)는 페이지 쓸기가 아닙니다.
        XCTAssertNil(
            GallerySwipeDetector.direction(
                translation: ViewerChromeSwipePoint(x: 10, y: -220),
                velocity: ViewerChromeSwipePoint(x: 20, y: -800),
                pageWidth: width
            )
        )
        // 가로 이동은 있지만 세로 이동이 더 크면 대각선 손길로 보고 받지 않습니다.
        XCTAssertNil(
            GallerySwipeDetector.direction(
                translation: ViewerChromeSwipePoint(x: -120, y: 160),
                pageWidth: width
            )
        )
        // 폭을 모르면 판정하지 않습니다.
        XCTAssertNil(
            GallerySwipeDetector.direction(
                translation: ViewerChromeSwipePoint(x: -200, y: 0),
                pageWidth: 0
            )
        )
        // 빠르게 밀다가 반대로 되돌린 경우(이동과 속도의 방향이 다름)는 빠른 쓸기로 치지 않습니다.
        XCTAssertNil(
            GallerySwipeDetector.direction(
                translation: ViewerChromeSwipePoint(x: 20, y: 0),
                velocity: ViewerChromeSwipePoint(x: -900, y: 0),
                pageWidth: width
            )
        )
    }

    func testSwipeRecognizerBeginsOnlyForHorizontalGestures() {
        // 가로로 움직이기 시작하면 페이지 넘김 인식기를 시작합니다.
        XCTAssertTrue(GallerySwipeDetector.shouldBegin(translation: ViewerChromeSwipePoint(x: -14, y: 3)))
        XCTAssertTrue(GallerySwipeDetector.shouldBegin(translation: ViewerChromeSwipePoint(x: 14, y: -3)))
        // 세로 쓸기(작은 화면으로 내리기·위쪽 막대 꺼내기)는 시작하지 않습니다.
        XCTAssertFalse(GallerySwipeDetector.shouldBegin(translation: ViewerChromeSwipePoint(x: 2, y: 14)))
        XCTAssertFalse(
            GallerySwipeDetector.shouldBegin(
                translation: ViewerChromeSwipePoint(x: 2, y: 8),
                velocity: ViewerChromeSwipePoint(x: 10, y: 600)
            )
        )
        // 아직 거의 움직이지 않았으면 시작하지 않습니다.
        XCTAssertFalse(GallerySwipeDetector.shouldBegin(translation: ViewerChromeSwipePoint(x: 2, y: 1)))
        // 가로로 빠르게 튕기는 손길은 이동이 작아도 시작합니다.
        XCTAssertTrue(
            GallerySwipeDetector.shouldBegin(
                translation: ViewerChromeSwipePoint(x: 1, y: 1),
                velocity: ViewerChromeSwipePoint(x: 600, y: 30)
            )
        )
        // 세로로 더 빠른 대각선 튕김은 페이지 넘김으로 보지 않습니다.
        XCTAssertFalse(
            GallerySwipeDetector.shouldBegin(
                translation: ViewerChromeSwipePoint(x: 4, y: 4),
                velocity: ViewerChromeSwipePoint(x: 300, y: 500)
            )
        )
    }

    // MARK: - 선택 값 문(Gate)

    func testGateAcceptsOnlyArmedAdjacentNeighborOnce() {
        var gate = GallerySwipeGate(validity: 1.5)
        // 문을 열지 않았으면 어떤 선택 값도 받지 않습니다.
        XCTAssertFalse(gate.consume(targetIndex: 2, currentIndex: 1, now: t0))

        gate.arm(.next, at: t0)
        // 반대 방향 이웃이나 멀리 떨어진 페이지는 받지 않고, 문도 닫히지 않습니다.
        XCTAssertFalse(gate.consume(targetIndex: 0, currentIndex: 1, now: t0.addingTimeInterval(0.2)))
        XCTAssertFalse(gate.consume(targetIndex: 3, currentIndex: 1, now: t0.addingTimeInterval(0.2)))
        XCTAssertFalse(gate.consume(targetIndex: 1, currentIndex: 1, now: t0.addingTimeInterval(0.2)))
        XCTAssertTrue(gate.isArmed)

        // 다음 페이지는 한 번만 받습니다.
        XCTAssertTrue(gate.consume(targetIndex: 2, currentIndex: 1, now: t0.addingTimeInterval(0.4)))
        XCTAssertFalse(gate.isArmed)
        // 이미 소비한 뒤 같은 선택 값이 다시 와도(프레임워크 되돌림) 받지 않습니다.
        XCTAssertFalse(gate.consume(targetIndex: 2, currentIndex: 1, now: t0.addingTimeInterval(0.5)))
    }

    func testGateExpiresAfterValidity() {
        var gate = GallerySwipeGate(validity: 1.5)
        gate.arm(.previous, at: t0)
        XCTAssertFalse(gate.consume(targetIndex: 0, currentIndex: 1, now: t0.addingTimeInterval(1.6)))
        // 만료된 문은 다음 쓸기로 다시 열립니다.
        gate.arm(.previous, at: t0.addingTimeInterval(5))
        XCTAssertTrue(gate.consume(targetIndex: 0, currentIndex: 1, now: t0.addingTimeInterval(5.3)))
    }

    // MARK: - 작은 화면(PiP)·뷰어 반복 전환에서도 영상과 타임라인이 그대로인지

    // swiftlint:disable:next function_body_length
    func testRepeatedMiniAndPiPCyclesNeverSwitchVideoWithoutUserSwipe() throws {
        // 갤러리: [사진, 영상 A, 영상 B, 영상 C]. 영상 A(index 1)를 보고 있습니다.
        let pageIDs = ["photo", "videoA", "videoB", "videoC"]
        var guardState = PlaybackSessionGuard()
        let tokenA = try XCTUnwrap(guardState.begin(itemID: "videoA"))
        var gate = GallerySwipeGate(validity: 1.5)
        var pictureInPicture = PictureInPictureSession()
        let pipGeneration = pictureInPicture.attach(token: tokenA)
        var now = t0
        var position: TimeInterval = 3
        let duration: TimeInterval = 30

        for cycle in 0 ..< 3 {
            // 1) 재생 중 위치가 0.5초마다 앞으로 나아갑니다.
            for _ in 0 ..< 4 {
                position += 0.5
                now = now.addingTimeInterval(0.5)
                XCTAssertEqual(
                    PlaybackHealthEvaluator.evaluateTimeline(
                        position: position,
                        duration: duration,
                        lastKnownPosition: position - 0.5,
                        rate: 1,
                        elapsedSinceLastSync: 0.5,
                        justRestoredFromPiP: false
                    ),
                    .healthy
                )
            }

            // 2) 작은 화면으로 내립니다(minimize): 문을 닫고, 화면이 사라지는 순간
            //    TabView가 사용자 쓸기 없이 이웃 페이지 선택 값을 되돌려 씁니다.
            gate.clear()
            now = now.addingTimeInterval(0.15)
            let spuriousTargets = [2, 0, 3] // 다음·이전·먼 페이지가 모두 들어옵니다.
            for target in spuriousTargets {
                XCTAssertFalse(
                    gate.consume(targetIndex: target, currentIndex: 1, now: now),
                    "cycle \(cycle): 사용자 쓸기 없이 선택 값이 바뀌면 안 됩니다"
                )
            }
            // 항목·세션 토큰은 그대로입니다.
            XCTAssertEqual(guardState.currentItemID, "videoA")
            XCTAssertTrue(guardState.isCurrent(tokenA))

            // 3) 작은 화면↔뷰어 전환 동안 화면 위치를 정확히 인계합니다(실제 플레이어 시간).
            let handoff = position + 0.23
            XCTAssertTrue(
                guardState.isCurrent(tokenA),
                "cycle \(cycle): 전환 뒤에도 같은 세션이어야 합니다"
            )
            // 인계 직후의 연속 시간 관찰은 정상 범위입니다.
            XCTAssertEqual(
                PlaybackHealthEvaluator.evaluateTimeline(
                    position: handoff,
                    duration: duration,
                    lastKnownPosition: position,
                    rate: 1,
                    elapsedSinceLastSync: 0.23,
                    justRestoredFromPiP: true
                ),
                .healthy
            )
            position = handoff

            // 4) 시스템 PiP를 켜고 끄는(뷰어↔백그라운드) 한 번의 주기를 섞습니다.
            XCTAssertEqual(pictureInPicture.toggle(), .start)
            XCTAssertTrue(pictureInPicture.receive(.didStart, generation: pipGeneration))
            XCTAssertTrue(
                pictureInPicture.acceptsRestore(
                    generation: pipGeneration,
                    tokenMatchesCurrent: guardState.isCurrent(tokenA)
                )
            )
            position += 1.2
            XCTAssertEqual(
                PlaybackHealthEvaluator.evaluateTimeline(
                    position: position,
                    duration: duration,
                    lastKnownPosition: position - 1.2,
                    rate: 1,
                    elapsedSinceLastSync: 1.2,
                    justRestoredFromPiP: false
                ),
                .healthy
            )
            XCTAssertEqual(pictureInPicture.toggle(), .stop)
            XCTAssertTrue(pictureInPicture.receive(.willStop, generation: pipGeneration))
            XCTAssertTrue(pictureInPicture.receive(.didStop, generation: pipGeneration))
            XCTAssertFalse(pictureInPicture.isActive)
            // PiP가 끝난 뒤에도 같은 영상입니다.
            XCTAssertEqual(guardState.currentItemID, "videoA")
            XCTAssertTrue(guardState.isCurrent(tokenA))
            XCTAssertEqual(pageIDs.firstIndex(of: "videoA"), 1)
        }

        // 5) 이제 사용자가 진짜로 다음 페이지로 씁니다: 쓸기 감지 → 문 열기 → 이웃 선택 값.
        let swipeTranslation = ViewerChromeSwipePoint(x: -150, y: 6)
        let direction = try XCTUnwrap(
            GallerySwipeDetector.direction(translation: swipeTranslation, pageWidth: 390)
        )
        XCTAssertEqual(direction, .next)
        gate.arm(direction, at: now)
        XCTAssertTrue(gate.consume(targetIndex: 2, currentIndex: 1, now: now.addingTimeInterval(0.25)))
        let tokenB = try XCTUnwrap(guardState.begin(itemID: pageIDs[2]))
        XCTAssertEqual(guardState.currentItemID, "videoB")
        XCTAssertFalse(guardState.isCurrent(tokenA))
        XCTAssertTrue(guardState.isCurrent(tokenB))

        // 6) 항목을 넘긴 뒤 B 화면에서 다시 3번 전환해도 A/B가 서로 섞이지 않습니다.
        var pictureInPictureB = PictureInPictureSession()
        let generationB = pictureInPictureB.attach(token: tokenB)
        for _ in 0 ..< 3 {
            XCTAssertFalse(gate.consume(targetIndex: 3, currentIndex: 2, now: now))
            XCTAssertEqual(pictureInPictureB.toggle(), .start)
            XCTAssertTrue(pictureInPictureB.receive(.didStart, generation: generationB))
            XCTAssertTrue(
                pictureInPictureB.acceptsRestore(
                    generation: generationB,
                    tokenMatchesCurrent: guardState.isCurrent(tokenB)
                )
            )
            // A 쪽 늦은 복귀 요청은 B 세션에서 거절됩니다.
            XCTAssertFalse(
                pictureInPictureB.acceptsRestore(
                    generation: generationB,
                    tokenMatchesCurrent: guardState.isCurrent(tokenA)
                )
            )
            XCTAssertEqual(pictureInPictureB.toggle(), .stop)
            XCTAssertTrue(pictureInPictureB.receive(.didStop, generation: generationB))
            XCTAssertEqual(guardState.currentItemID, "videoB")
        }
        // 타임라인도 한 방향으로만 이어졌습니다.
        XCTAssertGreaterThan(position, 10)
        XCTAssertLessThan(position, duration)
    }

    func testGallerySelectionAndMinimizedGateFlowThroughGuard() {
        // 문이 열린 뒤 항목이 바뀌면 새 세션 토큰이 나오고, 문은 다시 닫힌 상태여야 합니다.
        var gate = GallerySwipeGate(validity: 1.5)
        var guardState = PlaybackSessionGuard()
        _ = guardState.begin(itemID: "A")
        gate.arm(.next, at: t0)
        XCTAssertTrue(gate.consume(targetIndex: 1, currentIndex: 0, now: t0.addingTimeInterval(0.3)))
        _ = guardState.begin(itemID: "B")
        XCTAssertFalse(gate.consume(targetIndex: 2, currentIndex: 1, now: t0.addingTimeInterval(0.35)))
        XCTAssertEqual(guardState.currentItemID, "B")
    }

    // MARK: - 재생 시작 재시도·오류 분류

    func testStartRetryRetriesTwiceThenReportsFailure() {
        var retry = PlaybackStartRetry()
        XCTAssertEqual(
            retry.recordFailure(domain: "AVFoundationErrorDomain", code: -11_828),
            .retry(after: 0.35)
        )
        XCTAssertEqual(retry.failedAttempts, 1)
        XCTAssertEqual(
            retry.recordFailure(domain: "NSURLErrorDomain", code: PlaybackFailurePolicy.connectionLostCode),
            .retry(after: 0.8)
        )
        XCTAssertEqual(retry.failedAttempts, 2)
        // 세 번째 실패는 진짜 실패로 알립니다.
        XCTAssertEqual(
            retry.recordFailure(domain: "AVFoundationErrorDomain", code: -11_828),
            .reportFailure
        )
        XCTAssertEqual(retry.failedAttempts, 3)
    }

    func testStartRetryIgnoresCancellation() {
        var retry = PlaybackStartRetry()
        XCTAssertEqual(
            retry.recordFailure(domain: PlaybackFailurePolicy.urlErrorDomain, code: PlaybackFailurePolicy.cancelledCode),
            .giveUpSilently
        )
        XCTAssertEqual(retry.failedAttempts, 0)
        XCTAssertTrue(
            PlaybackFailurePolicy.isTransientNetworkFailure(
                domain: PlaybackFailurePolicy.urlErrorDomain,
                code: PlaybackFailurePolicy.timedOutCode
            )
        )
        XCTAssertTrue(
            PlaybackFailurePolicy.isTransientNetworkFailure(
                domain: PlaybackFailurePolicy.urlErrorDomain,
                code: PlaybackFailurePolicy.connectionLostCode
            )
        )
        XCTAssertFalse(
            PlaybackFailurePolicy.isTransientNetworkFailure(
                domain: PlaybackFailurePolicy.urlErrorDomain,
                code: PlaybackFailurePolicy.cancelledCode
            )
        )
    }

    // MARK: - 음량 설정

    func testPlaybackPreferencesVolumeRoundTripAndLegacyDecode() throws {
        var preferences = PlaybackPreferences()
        XCTAssertEqual(preferences.volume, 1, accuracy: 0.0001)
        preferences.setVolume(0.4)
        XCTAssertEqual(preferences.volume, 0.4, accuracy: 0.0001)
        // 범위 밖 값은 0...1로 맞춥니다.
        preferences.setVolume(3)
        XCTAssertEqual(preferences.volume, 1, accuracy: 0.0001)
        preferences.setVolume(-2)
        XCTAssertEqual(preferences.volume, 0, accuracy: 0.0001)
        preferences.setVolume(.nan)
        XCTAssertEqual(preferences.volume, 1, accuracy: 0.0001)

        preferences.setVolume(0.65)
        let data = try JSONEncoder().encode(preferences)
        let decoded = try JSONDecoder().decode(PlaybackPreferences.self, from: data)
        XCTAssertEqual(decoded.volume, 0.65, accuracy: 0.0001)

        // 음량 항목이 없던 예전 저장값은 기본값 1로 읽습니다.
        let legacyJSON = """
        {"rate":1,"endBehavior":"stop","scaleMode":"fit","subtitleSize":"normal","pipSafeMode":true}
        """
        let legacy = Data(legacyJSON.utf8)
        let fromLegacy = try JSONDecoder().decode(PlaybackPreferences.self, from: legacy)
        XCTAssertEqual(fromLegacy.volume, 1, accuracy: 0.0001)
        XCTAssertTrue(fromLegacy.pipSafeMode)
    }
}

// swiftlint:enable type_body_length
