// swiftlint:disable type_body_length
import Foundation
import VaultCore
import XCTest

/// PiP 반복·빠른 토글·항목 전환 경쟁 상태와 배경 전환 레이어 수명의 핵심 규칙을 검증합니다.
final class PlaybackSessionCoreTests: XCTestCase {
    private let urlA = URL(string: "http://127.0.0.1:9/a.mp4")
    private let urlB = URL(string: "http://127.0.0.1:9/b.mp4")

    // MARK: - 세션 세대

    func testSessionGuardRejectsPreviousItemAndGeneration() {
        var guardState = PlaybackSessionGuard()
        XCTAssertNil(guardState.currentToken)
        let tokenA = guardState.begin(itemID: "A")
        XCTAssertNotNil(tokenA)
        XCTAssertTrue(guardState.isCurrent(tokenA))
        XCTAssertTrue(guardState.isCurrent(tokenA, itemID: "A"))
        XCTAssertFalse(guardState.isCurrent(tokenA, itemID: "B"))

        // 항목을 넘기면 이전 항목 토큰은 모두 무효입니다.
        let tokenB = guardState.begin(itemID: "B")
        XCTAssertEqual(tokenB?.itemID, "B")
        XCTAssertNotEqual(tokenA?.generation, tokenB?.generation)
        XCTAssertFalse(guardState.isCurrent(tokenA))
        XCTAssertTrue(guardState.isCurrent(tokenB))

        // 같은 항목을 다시 묶어도(화질 변경·복구) 이전 세대는 무효입니다.
        let renewed = guardState.renew()
        XCTAssertEqual(renewed?.itemID, "B")
        XCTAssertNotEqual(renewed?.generation, tokenB?.generation)
        XCTAssertFalse(guardState.isCurrent(tokenB))
        XCTAssertTrue(guardState.isCurrent(renewed))

        guardState.invalidate()
        XCTAssertNil(guardState.currentToken)
        XCTAssertFalse(guardState.isCurrent(renewed))
        XCTAssertNil(guardState.renew())
        XCTAssertTrue(guardState.isCurrent(nil) == false)
    }

    // MARK: - 자가 점검

    func testBindingHealthReleasesStaleSessionOrItem() {
        let token = PlaybackSessionToken(itemID: "A", generation: 3)
        let fresh = PlaybackSessionToken(itemID: "A", generation: 4)

        let stale = PlaybackHealthEvaluator.evaluateBinding(
            currentToken: fresh,
            currentItemID: "A",
            currentURL: urlA,
            boundToken: token,
            boundItemID: "A",
            boundURL: urlA,
            playerAssetURL: urlA,
            viewModelPosition: 12,
            duration: 100
        )
        XCTAssertEqual(stale, .releaseStale(reason: .staleSession))

        let wrongItem = PlaybackHealthEvaluator.evaluateBinding(
            currentToken: fresh,
            currentItemID: "A",
            currentURL: urlA,
            boundToken: fresh,
            boundItemID: "B",
            boundURL: urlA,
            playerAssetURL: urlA,
            viewModelPosition: 12,
            duration: 100
        )
        XCTAssertEqual(wrongItem, .releaseStale(reason: .staleSession))
    }

    func testBindingHealthDetectsMismatchedAssetAndStream() {
        let fresh = PlaybackSessionToken(itemID: "A", generation: 4)

        let wrongAsset = PlaybackHealthEvaluator.evaluateBinding(
            currentToken: fresh,
            currentItemID: "A",
            currentURL: urlA,
            boundToken: fresh,
            boundItemID: "A",
            boundURL: urlA,
            playerAssetURL: urlB,
            viewModelPosition: 12,
            duration: 100
        )
        XCTAssertEqual(wrongAsset, .rebind(reason: .itemMismatch, position: 12))

        let wrongStream = PlaybackHealthEvaluator.evaluateBinding(
            currentToken: fresh,
            currentItemID: "A",
            currentURL: urlB,
            boundToken: fresh,
            boundItemID: "A",
            boundURL: urlA,
            playerAssetURL: urlA,
            viewModelPosition: 12,
            duration: 100
        )
        XCTAssertEqual(wrongStream, .rebind(reason: .streamMismatch, position: 12))

        let healthy = PlaybackHealthEvaluator.evaluateBinding(
            currentToken: fresh,
            currentItemID: "A",
            currentURL: urlA,
            boundToken: fresh,
            boundItemID: "A",
            boundURL: urlA,
            playerAssetURL: urlA,
            viewModelPosition: 12,
            duration: 100
        )
        XCTAssertEqual(healthy, .healthy)
    }

    func testTimelineHealthRejectsInvalidOutOfRangeAndRestoreJump() {
        let invalid = PlaybackHealthEvaluator.evaluateTimeline(
            position: .nan,
            duration: 100,
            lastKnownPosition: 42,
            rate: 1,
            elapsedSinceLastSync: 0.5,
            justRestoredFromPiP: true
        )
        XCTAssertEqual(invalid, .resync(reason: .invalidTime, position: 42))

        let negative = PlaybackHealthEvaluator.evaluateTimeline(
            position: -5,
            duration: 100,
            lastKnownPosition: 42,
            rate: 1,
            elapsedSinceLastSync: 0.5,
            justRestoredFromPiP: false
        )
        XCTAssertEqual(negative, .resync(reason: .invalidTime, position: 42))

        let tooFar = PlaybackHealthEvaluator.evaluateTimeline(
            position: 150,
            duration: 100,
            lastKnownPosition: 90,
            rate: 1,
            elapsedSinceLastSync: 0.5,
            justRestoredFromPiP: false
        )
        XCTAssertEqual(tooFar, .resync(reason: .outOfRangeTime, position: 90))

        // PiP 복귀 직후 이전 항목·옛 위치(0 등)로 튀는 비정상 점프를 잡아냅니다.
        let jump = PlaybackHealthEvaluator.evaluateTimeline(
            position: 1,
            duration: 100,
            lastKnownPosition: 42,
            rate: 1,
            elapsedSinceLastSync: 0.5,
            justRestoredFromPiP: true
        )
        XCTAssertEqual(jump, .resync(reason: .restoreJump, position: 42))

        // 정상적으로 조금 나아진 위치는 그대로 받아들입니다.
        let normal = PlaybackHealthEvaluator.evaluateTimeline(
            position: 44,
            duration: 100,
            lastKnownPosition: 42,
            rate: 1,
            elapsedSinceLastSync: 1.5,
            justRestoredFromPiP: true
        )
        XCTAssertEqual(normal, .healthy)
    }

    func testTimelineHealthAllowsLongBackgroundPiPAdvance() {
        // PiP를 오래 켜 두어 마지막 동기화 뒤 2분이 지났다면 2분만큼 나아진 것은 정상입니다.
        let advanced = PlaybackHealthEvaluator.evaluateTimeline(
            position: 162,
            duration: 600,
            lastKnownPosition: 42,
            rate: 1,
            elapsedSinceLastSync: 121,
            justRestoredFromPiP: true
        )
        XCTAssertEqual(advanced, .healthy)

        // 배속 2배에서 30초 동안 60초 나아진 것도 정상입니다.
        let doubled = PlaybackHealthEvaluator.evaluateTimeline(
            position: 102,
            duration: 600,
            lastKnownPosition: 42,
            rate: 2,
            elapsedSinceLastSync: 30.5,
            justRestoredFromPiP: true
        )
        XCTAssertEqual(doubled, .healthy)

        // 경과 시간과 무관하게 범위를 벗어나거나 음수면 여전히 잡아냅니다.
        let clamped = PlaybackHealthEvaluator.clampedPosition(999, duration: 100)
        XCTAssertEqual(clamped, 100)
        XCTAssertEqual(PlaybackHealthEvaluator.clampedPosition(.infinity, duration: 100), 0)
    }

    // MARK: - PiP 생명 주기

    func testPictureInPictureSessionFiveCyclesStayConsistent() {
        var session = PictureInPictureSession()
        let token = PlaybackSessionToken(itemID: "A", generation: 1)
        let generation = session.attach(token: token)

        for cycle in 1 ... 5 {
            XCTAssertEqual(session.toggle(), .start)
            XCTAssertTrue(session.receive(.willStart, generation: generation))
            XCTAssertTrue(session.receive(.didStart, generation: generation))
            XCTAssertTrue(session.isActive)
            XCTAssertFalse(session.isStarting)
            // 5회 모두 같은 세대·토큰으로 복귀를 받아들입니다.
            XCTAssertTrue(session.acceptsRestore(generation: generation, tokenMatchesCurrent: true))

            XCTAssertEqual(session.toggle(), .stop)
            XCTAssertTrue(session.receive(.willStop, generation: generation))
            XCTAssertTrue(session.receive(.didStop, generation: generation))
            XCTAssertFalse(session.isActive, "cycle \(cycle)")
            XCTAssertTrue(session.acceptsRestore(generation: generation, tokenMatchesCurrent: true) == false)
        }
        XCTAssertEqual(session.generation, generation)
        XCTAssertTrue(session.receive(.failedToStart, generation: generation))
    }

    func testPictureInPictureRapidTogglesDoNotOverlapStarts() {
        var session = PictureInPictureSession()
        let generation = session.attach(token: nil)

        // 시작 요청 직후 다시 누르면 시작을 취소하고, AVKit이 늦게 시작을 알리면 바로 멈추도록 표시합니다.
        XCTAssertEqual(session.toggle(), .start)
        XCTAssertTrue(session.isStarting)
        XCTAssertEqual(session.toggle(), .cancelPendingStart)
        XCTAssertFalse(session.isStarting)
        XCTAssertTrue(session.receive(.didStart, generation: generation))
        XCTAssertTrue(session.isActive)
        XCTAssertTrue(session.takeStopAfterStartIfNeeded())
        XCTAssertFalse(session.takeStopAfterStartIfNeeded())
        XCTAssertTrue(session.receive(.didStop, generation: generation))

        // 여러 번 번갈아 눌러도 시작 요청이 겹쳐 두 번 나가지 않습니다.
        for _ in 0 ..< 4 {
            XCTAssertEqual(session.toggle(), .start)
            XCTAssertEqual(session.toggle(), .cancelPendingStart)
        }
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(session.generation, generation)
        XCTAssertFalse(session.acceptsRestore(generation: generation, tokenMatchesCurrent: true))
    }

    func testPictureInPictureStaleGenerationEventsAreIgnored() {
        var session = PictureInPictureSession()
        let oldGeneration = session.attach(token: PlaybackSessionToken(itemID: "A", generation: 1))
        _ = session.toggle()
        _ = session.receive(.didStart, generation: oldGeneration)
        XCTAssertTrue(session.isActive)

        // 플레이어를 새로 묶으면 새 세대가 열리고, 이전 컨트롤러의 늦은 종료·복귀는 무시됩니다.
        let newGeneration = session.rebind(token: PlaybackSessionToken(itemID: "A", generation: 2))
        XCTAssertNotEqual(newGeneration, oldGeneration)
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(session.receive(.willStop, generation: oldGeneration))
        XCTAssertFalse(session.receive(.didStop, generation: oldGeneration))
        XCTAssertTrue(session.receive(.didStart, generation: newGeneration))
        XCTAssertTrue(session.isActive)
        XCTAssertFalse(session.acceptsRestore(generation: oldGeneration, tokenMatchesCurrent: true))
        XCTAssertTrue(session.acceptsRestore(generation: newGeneration, tokenMatchesCurrent: true))
        XCTAssertFalse(session.acceptsRestore(generation: newGeneration, tokenMatchesCurrent: false))
    }

    // MARK: - 실제 경쟁 상태 시뮬레이션

    func testSwipeToNextVideoWhilePiPIsActiveIsolatesOldSession() throws {
        // A를 보며 PiP를 켜 둔 채 B로 넘기는 상황을 재생 세션·PiP 세션·타임라인 점검으로 재현합니다.
        var guardState = PlaybackSessionGuard()
        let tokenA = try XCTUnwrap(guardState.begin(itemID: "A"))
        var pictureInPicture = PictureInPictureSession()
        let generationA = pictureInPicture.attach(token: tokenA)
        _ = pictureInPicture.toggle()
        _ = pictureInPicture.receive(.didStart, generation: generationA)

        // B로 넘기면 세대가 바뀌어 A의 시간·길이·복귀·종료 콜백이 모두 거절됩니다.
        let tokenB = try XCTUnwrap(guardState.begin(itemID: "B"))
        XCTAssertFalse(guardState.isCurrent(tokenA))
        XCTAssertTrue(guardState.isCurrent(tokenB))
        let staleTick = PlaybackHealthEvaluator.evaluateBinding(
            currentToken: guardState.currentToken,
            currentItemID: guardState.currentItemID,
            currentURL: urlB,
            boundToken: tokenA,
            boundItemID: "A",
            boundURL: urlA,
            playerAssetURL: urlA,
            viewModelPosition: 0,
            duration: 0
        )
        XCTAssertEqual(staleTick, .releaseStale(reason: .staleSession))
        XCTAssertFalse(pictureInPicture.acceptsRestore(generation: generationA, tokenMatchesCurrent: guardState.isCurrent(tokenA)))

        // B 화면이 새 PiP 세션을 만들고 3회 반복해도 아무 문제가 없습니다.
        var pictureInPictureB = PictureInPictureSession()
        let generationB = pictureInPictureB.attach(token: tokenB)
        // A 쪽 컨트롤러에서 늦게 도착한 종료 콜백은 A 세션에만 닿고 B의 상태는 건드리지 않습니다.
        XCTAssertTrue(pictureInPicture.receive(.didStop, generation: generationA))
        XCTAssertFalse(pictureInPictureB.isActive)
        for _ in 0 ..< 3 {
            XCTAssertEqual(pictureInPictureB.toggle(), .start)
            XCTAssertTrue(pictureInPictureB.receive(.didStart, generation: generationB))
            XCTAssertTrue(pictureInPictureB.acceptsRestore(generation: generationB, tokenMatchesCurrent: guardState.isCurrent(tokenB)))
            XCTAssertEqual(pictureInPictureB.toggle(), .stop)
            XCTAssertTrue(pictureInPictureB.receive(.didStop, generation: generationB))
        }
        XCTAssertTrue(guardState.isCurrent(tokenB))
        XCTAssertEqual(guardState.currentItemID, "B")
    }

    func testFivePiPCyclesWithExternalTicksStayOnSameItemAndTimeline() throws {
        var guardState = PlaybackSessionGuard()
        let token = try XCTUnwrap(guardState.begin(itemID: "video"))
        var pictureInPicture = PictureInPictureSession()
        let generation = pictureInPicture.attach(token: token)
        var position: TimeInterval = 10
        let duration: TimeInterval = 600

        for _ in 0 ..< 5 {
            _ = pictureInPicture.toggle()
            _ = pictureInPicture.receive(.willStart, generation: generation)
            _ = pictureInPicture.receive(.didStart, generation: generation)
            // PiP가 떠 있는 동안 0.5초마다 외부 재생 위치가 갱신됩니다.
            for _ in 0 ..< 6 {
                let tick = position + 0.5
                XCTAssertEqual(
                    PlaybackHealthEvaluator.evaluateTimeline(
                        position: tick,
                        duration: duration,
                        lastKnownPosition: position,
                        rate: 1,
                        elapsedSinceLastSync: 0.5,
                        justRestoredFromPiP: false
                    ),
                    .healthy
                )
                XCTAssertTrue(guardState.isCurrent(token))
                position = tick
            }
            // 복귀: 마지막 동기화가 0.5초 전이면 그만큼만 나아진 위치를 정상으로 받아들입니다.
            XCTAssertTrue(pictureInPicture.acceptsRestore(generation: generation, tokenMatchesCurrent: guardState.isCurrent(token)))
            let restored = position + 0.5
            XCTAssertEqual(
                PlaybackHealthEvaluator.evaluateTimeline(
                    position: restored,
                    duration: duration,
                    lastKnownPosition: position,
                    rate: 1,
                    elapsedSinceLastSync: 0.5,
                    justRestoredFromPiP: true
                ),
                .healthy
            )
            position = restored
            _ = pictureInPicture.toggle()
            _ = pictureInPicture.receive(.willStop, generation: generation)
            _ = pictureInPicture.receive(.didStop, generation: generation)
            XCTAssertFalse(pictureInPicture.isActive)
        }
        // 다섯 번을 오가도 항목과 시간은 단조롭게 이어집니다.
        XCTAssertEqual(guardState.currentItemID, "video")
        XCTAssertEqual(position, 27.5, accuracy: 0.001)
    }

    // MARK: - 배경 전환·영상 표면

    func testVideoSurfaceDetachesInBackgroundAndReattachesOnForeground() {
        var surface = VideoSurfaceState()
        XCTAssertEqual(surface.handle(.enteredBackground), .detachPlayer)
        XCTAssertTrue(surface.isPlayerDetached)
        // 중복 알림은 아무 일도 하지 않습니다.
        XCTAssertEqual(surface.handle(.enteredBackground), .none)
        XCTAssertEqual(surface.handle(.willEnterForeground), .attachPlayer)
        XCTAssertFalse(surface.isPlayerDetached)
        XCTAssertEqual(surface.handle(.becameActive), .none)

        // 배경→복귀를 여러 번 반복해도 매번 한 번씩만 떼고 붙입니다.
        for _ in 0 ..< 5 {
            XCTAssertEqual(surface.handle(.enteredBackground), .detachPlayer)
            XCTAssertEqual(surface.handle(.becameActive), .attachPlayer)
        }
    }

    func testVideoSurfaceKeepsPlayerAttachedWhilePiPIsActive() {
        var surface = VideoSurfaceState()
        XCTAssertEqual(surface.handle(.pictureInPictureDidStart), .none)
        XCTAssertTrue(surface.isPictureInPictureActive)
        // PiP 중 배경으로 가도 레이어에서 떼지 않습니다.
        XCTAssertEqual(surface.handle(.enteredBackground), .none)
        XCTAssertFalse(surface.isPlayerDetached)
        // PiP 중 포그라운드 복귀도 그대로 둡니다.
        XCTAssertEqual(surface.handle(.willEnterForeground), .none)
        XCTAssertEqual(surface.handle(.pictureInPictureDidStop), .none)
        XCTAssertFalse(surface.isPictureInPictureActive)
        XCTAssertFalse(surface.isPlayerDetached)
    }

    func testVideoSurfaceReattachesWhenAutoPiPStartsAfterBackgroundDetach() {
        // 배경 알림이 먼저 오고 AVKit의 자동 PiP 시작 알림이 늦게 오는 순서를 재현합니다.
        var surface = VideoSurfaceState()
        XCTAssertEqual(surface.handle(.enteredBackground), .detachPlayer)
        XCTAssertTrue(surface.isPlayerDetached)
        XCTAssertEqual(surface.handle(.pictureInPictureWillStart), .attachPlayer)
        XCTAssertFalse(surface.isPlayerDetached)
        XCTAssertTrue(surface.isPictureInPictureActive)
        // PiP가 배경에서 끝나면 다시 떼고, 포그라운드에서 다시 붙입니다.
        XCTAssertEqual(surface.handle(.pictureInPictureDidStop), .detachPlayer)
        XCTAssertTrue(surface.isPlayerDetached)
        XCTAssertEqual(surface.handle(.willEnterForeground), .attachPlayer)
        XCTAssertFalse(surface.isPlayerDetached)
    }

    func testVideoSurfacePiPAndBackgroundCyclesDoNotInterleaveWrongly() {
        var surface = VideoSurfaceState()
        for _ in 0 ..< 5 {
            // 포그라운드에서 PiP를 켜고 → 종료 → 배경 → 복귀 → 다시 PiP
            XCTAssertEqual(surface.handle(.pictureInPictureDidStart), .none)
            XCTAssertEqual(surface.handle(.enteredBackground), .none)
            XCTAssertEqual(surface.handle(.willEnterForeground), .none)
            XCTAssertEqual(surface.handle(.pictureInPictureDidStop), .none)
            XCTAssertEqual(surface.handle(.enteredBackground), .detachPlayer)
            XCTAssertEqual(surface.handle(.becameActive), .attachPlayer)
        }
        XCTAssertFalse(surface.isPlayerDetached)
        XCTAssertFalse(surface.isPictureInPictureActive)
        XCTAssertFalse(surface.isInBackground)
    }

    func testVideoSurfaceRecoveryAlwaysReattachesAndRefreshesPiP() {
        var surface = VideoSurfaceState()
        XCTAssertEqual(surface.handle(.recoveryRequested), .attachPlayerAndRefreshPictureInPicture)
        // 배경에서 떼어 둔 상태에서 복구를 눌러도 즉시 다시 붙이고 PiP 연결을 새로 맞춥니다.
        XCTAssertEqual(surface.handle(.enteredBackground), .detachPlayer)
        XCTAssertEqual(surface.handle(.recoveryRequested), .attachPlayerAndRefreshPictureInPicture)
        XCTAssertFalse(surface.isPlayerDetached)
        XCTAssertEqual(surface.handle(.recoveryRequested, hasPlayer: false), .none)
    }

    func testVideoSurfacePlayerReplacementRespectsBackgroundAndPiP() {
        var surface = VideoSurfaceState()
        XCTAssertEqual(surface.handlePlayerReplaced(hasPlayer: true), .attachPlayer)
        XCTAssertEqual(surface.handle(.enteredBackground), .detachPlayer)
        // 배경 중 화질 변경·재바인딩으로 플레이어가 바뀌어도 레이어에 붙이지 않습니다.
        XCTAssertEqual(surface.handlePlayerReplaced(hasPlayer: true), .detachPlayer)
        XCTAssertTrue(surface.isPlayerDetached)
        XCTAssertEqual(surface.handle(.becameActive), .attachPlayer)

        // PiP 중 플레이어가 바뀌면 PiP가 영상을 이어 그릴 수 있게 붙입니다.
        XCTAssertEqual(surface.handle(.pictureInPictureDidStart), .none)
        XCTAssertEqual(surface.handlePlayerReplaced(hasPlayer: true), .attachPlayer)
        XCTAssertFalse(surface.isPlayerDetached)
    }

    // MARK: - PiP 안전 모드 설정

    func testPlaybackPreferencesPiPSafeModeRoundTripAndLegacyDecode() throws {
        var preferences = PlaybackPreferences()
        XCTAssertFalse(preferences.pipSafeMode)
        preferences.pipSafeMode = true
        let encoded = try JSONEncoder().encode(preferences)
        let decoded = try JSONDecoder().decode(PlaybackPreferences.self, from: encoded)
        XCTAssertTrue(decoded.pipSafeMode)
        XCTAssertEqual(decoded, preferences)

        // 안전 모드 항목이 없던 예전 저장값도 기본값(false)으로 읽습니다.
        let legacy = Data("{\"rate\":1,\"endBehavior\":\"stop\",\"scaleMode\":\"fit\",\"subtitleSize\":\"normal\"}".utf8)
        let old = try JSONDecoder().decode(PlaybackPreferences.self, from: legacy)
        XCTAssertFalse(old.pipSafeMode)
    }
}

// swiftlint:enable type_body_length
